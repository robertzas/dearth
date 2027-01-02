import 'dart:convert';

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

/// Admin role/admin management from Settings → Hub uses the Hub's admin device
/// route because `devices.role` is Hub-owned (FR-ADM-01, SEC-15).
void main() {
  testWidgets('FR-ADM-01: a Hub admin changes another display’s role and admin rights through the admin route', (tester) async {
    final handle = tester.ensureSemantics();
    var devices = <Map<String, Object?>>[
      {'id': 'dev-frame', 'name': 'Kitchen frame', 'role': 'kitchen', 'admin': true, 'online': true},
      {'id': 'dev-kid', 'name': 'Kid tablet', 'role': 'kid_room', 'admin': false, 'online': true},
      {'id': 'dev-custom', 'name': 'Hall display', 'role': 'custom', 'admin': false, 'online': false},
    ];
    final posts = <(String, Map<String, Object?>)>[];
    http.Response ok(Object body) => http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
    final api = HubApi(
      Uri.parse('http://hub.test'),
      token: 't',
      client: MockClient((req) async {
        switch ((req.method, req.url.path)) {
          case ('GET', '/api/admin/status'):
            return ok({'hub': {'version': 'test', 'seq': 1}, 'devices': devices, 'pendingPairings': <Object>[]});
          case ('POST', final String path) when path.startsWith('/api/admin/devices/'):
            final id = path.split('/').last;
            final body = jsonDecode(req.body) as Map<String, Object?>;
            posts.add((id, body));
            devices = [
              for (final d in devices)
                if (d['id'] == id)
                  {
                    ...d,
                    if (body['role'] is String) 'role': body['role'],
                    if (body['admin'] is bool) 'admin': body['admin'],
                  }
                else
                  d,
            ];
            return ok({'ok': true});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await AppHarness.boot(
      tester,
      overrides: [
        initialSessionProvider.overrideWithValue(
          const Session(
            mode: SessionMode.hub,
            hubUrl: 'http://hub.test',
            deviceId: 'dev-frame',
            token: 't',
            admin: true,
            deviceName: 'Kitchen frame',
          ),
        ),
        hubApiProvider.overrideWithValue(api),
        syncClientProvider.overrideWithValue(null),
      ],
    );
    await h.settle(12);
    h.container.read(routerProvider).go('/settings/hub');
    await h.settle(10);

    expect(byId('hub.device.dev-kid'), findsOneWidget);
    expect(byId('hub.device.dev-frame.role'), findsOneWidget, reason: 'an admin can change this display’s role through the admin route');
    expect(byId('hub.device.dev-frame.remove'), findsNothing, reason: 'this display leaves with Disconnect, not Remove');
    expect(byId('hub.device.dev-kid.role'), findsOneWidget);
    expect(byId('hub.device.dev-kid.remove'), findsOneWidget, reason: 'existing remove control stays');
    expectNoFallbackText();

    await tester.ensureVisible(byId('hub.device.dev-kid.role'));
    await tester.tap(byId('hub.device.dev-kid.role'));
    await h.settle();
    expect(byId('hub.device.dev-kid.sheet'), findsOneWidget);
    expect(byId('hub.device.dev-kid.role.entry'), findsNothing, reason: 'Entry has no layout yet (UX-16/L3)');
    await tester.ensureVisible(byId('hub.device.dev-kid.role.kitchen'));
    await tester.tap(byId('hub.device.dev-kid.role.kitchen'));
    await h.settle(2);
    await tester.ensureVisible(byId('hub.device.dev-kid.admin'));
    await tester.tap(byId('hub.device.dev-kid.admin'));
    await h.settle(2);
    await tester.ensureVisible(byId('hub.device.dev-kid.save'));
    await tester.tap(byId('hub.device.dev-kid.save'));
    await h.settle(15);

    expect(posts, hasLength(1));
    expect(posts.single.$1, 'dev-kid');
    expect(posts.single.$2, {'admin': true, 'role': 'kitchen'});
    expect(labelOf(tester, 'hub.device.dev-kid'), contains('kitchen'));
    expect(labelOf(tester, 'hub.device.dev-kid'), contains('admin'));

    // A custom device (not assignable) can still be moved to an assignable
    // role, and Entry is not offered until its layout exists (UX-16/L3).
    await tester.ensureVisible(byId('hub.device.dev-custom.role'));
    await tester.tap(byId('hub.device.dev-custom.role'));
    await h.settle();
    expect(byId('hub.device.dev-custom.sheet'), findsOneWidget);
    expect(byId('hub.device.dev-custom.role.entry'), findsNothing);
    await tester.ensureVisible(byId('hub.device.dev-custom.role.personal'));
    await tester.tap(byId('hub.device.dev-custom.role.personal'));
    await h.settle(2);
    await tester.ensureVisible(byId('hub.device.dev-custom.save'));
    await tester.tap(byId('hub.device.dev-custom.save'));
    await h.settle(15);

    expect(posts, hasLength(2));
    expect(posts.last.$1, 'dev-custom');
    expect(posts.last.$2, {'admin': false, 'role': 'personal'});
    expect(labelOf(tester, 'hub.device.dev-custom'), contains('personal'));
    expectNoFallbackText();
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-ADM-01: a successful status poll clears the previous Hub error', (tester) async {
    final handle = tester.ensureSemantics();
    var fail = true;
    http.Response ok(Object body) => http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
    final api = HubApi(
      Uri.parse('http://hub.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/status') {
          if (fail) {
            return http.Response(jsonEncode({'error': 'boom', 'message': 'Status unavailable'}), 500, headers: {'content-type': 'application/json'});
          }
          return ok({
            'hub': {'version': 'test', 'seq': 1},
            'devices': [
              {'id': 'dev-frame', 'name': 'Kitchen frame', 'role': 'kitchen', 'admin': true, 'online': true},
            ],
            'pendingPairings': <Object>[],
          });
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await AppHarness.boot(
      tester,
      overrides: [
        initialSessionProvider.overrideWithValue(
          const Session(
            mode: SessionMode.hub,
            hubUrl: 'http://hub.test',
            deviceId: 'dev-frame',
            token: 't',
            admin: true,
            deviceName: 'Kitchen frame',
          ),
        ),
        hubApiProvider.overrideWithValue(api),
        syncClientProvider.overrideWithValue(null),
      ],
    );
    await h.settle(12);
    h.container.read(routerProvider).go('/settings/hub');
    await h.settle(10);
    expect(find.text('Status unavailable'), findsOneWidget);

    fail = false;
    await tester.pump(const Duration(seconds: 10));
    for (var i = 0; i < 100 && byId('hub.device.dev-frame').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(byId('hub.device.dev-frame'), findsOneWidget);
    expect(find.text('Status unavailable'), findsNothing, reason: 'a successful poll clears the old error footer');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-ADM-01: a Solo admin changes this display’s role through the admin device route', (tester) async {
    final handle = tester.ensureSemantics();
    final devices = <Map<String, Object?>>[
      {'id': 'dev-solo', 'name': 'Kitchen', 'role': 'kitchen', 'admin': true, 'online': true},
    ];
    final posts = <(String, Map<String, Object?>)>[];
    http.Response ok(Object body) => http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        switch ((req.method, req.url.path)) {
          case ('GET', '/api/admin/status'):
            return ok({'hub': {'version': 'test', 'seq': 1}, 'devices': devices, 'pendingPairings': <Object>[]});
          case ('POST', final String path) when path.startsWith('/api/admin/devices/'):
            final id = path.split('/').last;
            final body = jsonDecode(req.body) as Map<String, Object?>;
            posts.add((id, body));
            devices[0] = {...devices[0], if (body['role'] is String) 'role': body['role']};
            return ok({'ok': true});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await AppHarness.boot(
      tester,
      overrides: [
        initialSessionProvider.overrideWithValue(
          const Session(
            mode: SessionMode.solo,
            hubUrl: 'http://solo.test',
            deviceId: 'dev-solo',
            token: 't',
            admin: true,
            deviceName: 'Kitchen',
          ),
        ),
        hubApiProvider.overrideWithValue(api),
        syncClientProvider.overrideWithValue(null),
      ],
    );
    await h.settle(12);
    h.container.read(routerProvider).go('/settings/hub');
    await h.settle(10);

    expect(byId('hub.device.dev-solo.role'), findsOneWidget);
    await tester.ensureVisible(byId('hub.device.dev-solo.role'));
    await tester.tap(byId('hub.device.dev-solo.role'));
    await h.settle();
    expect(byId('hub.device.dev-solo.sheet'), findsOneWidget);
    expect(byId('hub.device.dev-solo.admin'), findsNothing, reason: 'self role edit does not offer changing own admin rights');
    expect(byId('hub.device.dev-solo.role.kid_room'), findsNothing, reason: 'self role edit cannot restrict the admin display into kid room');
    await tester.ensureVisible(byId('hub.device.dev-solo.role.personal'));
    await tester.tap(byId('hub.device.dev-solo.role.personal'));
    await h.settle(2);
    await tester.ensureVisible(byId('hub.device.dev-solo.save'));
    await tester.tap(byId('hub.device.dev-solo.save'));
    await h.settle(15);
    expect(posts, hasLength(1));
    expect(posts.single.$1, 'dev-solo');
    expect(posts.single.$2, equals({'role': 'personal'}));
    // The Hub would reconnect this device with the new role; reflect that Welcome.
    await h.container.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'dev-solo', role: DeviceRole.personal, admin: true);
    await h.settle(3);
    expect(labelOf(tester, 'hub.device.dev-solo'), contains('Personal'));
    expectNoFallbackText();
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-ADM-01/SEC-15: a Solo admin restricted to kid room keeps Hub & devices reachable and can change its role back', (tester) async {
    final handle = tester.ensureSemantics();
    final devices = <Map<String, Object?>>[
      {'id': 'dev-solo', 'name': 'Kitchen', 'role': 'kid_room', 'admin': true, 'online': true},
    ];
    final posts = <(String, Map<String, Object?>)>[];
    http.Response ok(Object body) => http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        switch ((req.method, req.url.path)) {
          case ('GET', '/api/admin/status'):
            return ok({'hub': {'version': 'test', 'seq': 1}, 'devices': devices, 'pendingPairings': <Object>[]});
          case ('POST', '/api/auth/unlock'):
            final now = DateTime.utc(2026, 10, 3).millisecondsSinceEpoch;
            return ok({'profileId': 'p-mom', 'proof': 'proof-1', 'untilMs': now + 90000, 'nowMs': now, 'ttlMs': 90000});
          case ('POST', final String path) when path.startsWith('/api/admin/devices/'):
            final id = path.split('/').last;
            final body = jsonDecode(req.body) as Map<String, Object?>;
            posts.add((id, body));
            devices[0] = {...devices[0], if (body['role'] is String) 'role': body['role']};
            return ok({'ok': true});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await AppHarness.boot(
      tester,
      overrides: [
        initialSessionProvider.overrideWithValue(
          const Session(
            mode: SessionMode.solo,
            hubUrl: 'http://solo.test',
            deviceId: 'dev-solo',
            token: 't',
            role: DeviceRole.kidRoom,
            admin: true,
            deviceName: 'Kitchen',
          ),
        ),
        hubApiProvider.overrideWithValue(api),
        syncClientProvider.overrideWithValue(null),
      ],
    );
    await h.settle(12);
    await tester.runAsync(() async {
      final seed = Mutator(store: SyncStore(h.db), clock: HlcClock('seed'), sink: (_) async {});
      await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1), 'sort_key': 'a'});
    });
    await h.settle(6);
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    await h.settle(4);
    // The router keeps /settings/hub reachable for an admin restricted role.
    h.container.read(routerProvider).go('/settings/hub');
    await h.settle(10);
    expect(byId('hub.device.dev-solo.role'), findsOneWidget);
    expect(byId('settings.restricted'), findsOneWidget);
    expect(find.textContaining('Hub & devices'), findsWidgets, reason: 'restricted Solo copy points at the reachable Hub section');

    await tester.ensureVisible(byId('hub.device.dev-solo.role'));
    await tester.tap(byId('hub.device.dev-solo.role'));
    await h.settle();
    expect(byId('hub.device.dev-solo.sheet'), findsOneWidget);
    expect(byId('hub.device.dev-solo.role.kid_room'), findsNothing);
    await tester.ensureVisible(byId('hub.device.dev-solo.role.kitchen'));
    await tester.tap(byId('hub.device.dev-solo.role.kitchen'));
    await h.settle(2);
    await tester.tap(byId('hub.device.dev-solo.save'));
    await h.settle(15);
    expect(posts, hasLength(1));
    expect(posts.single.$2, equals({'role': 'kitchen'}));
    await h.container.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'dev-solo', role: DeviceRole.kitchen, admin: true);
    await h.settle(4);
    h.container.read(routerProvider).go('/settings/hub');
    await h.settle(8);
    expect(byId('hub.device.dev-solo.role'), findsOneWidget);
    expect(labelOf(tester, 'hub.device.dev-solo'), contains('Kitchen'));
    expectNoFallbackText();
    await h.shutdown();
    handle.dispose();
  });
}
