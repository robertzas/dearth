import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/app_harness.dart';

/// A revoked display must never be trapped on /unpaired: kitchen/personal
/// displays verify a grown-up PIN locally (the revoked token cannot mint a Hub
/// proof), while restricted roles use the local hold-to-pair path.
void main() {
  Future<AppHarness> boot(
    WidgetTester tester, {
    required String role,
    bool admin = false,
    List<Map<String, Object?>> profiles = const [],
    required List<String> calls,
  }) async {
    final db = DearthDb(NativeDatabase.memory());
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('devices', 'd-hall', {'name': 'Hall display', 'role': role});
    await seed.upsert('notes', 'n-local', {'body': 'local copy'});
    for (final p in profiles) {
      final id = '${p['id']}';
      await seed.upsert('profiles', id, {
        for (final e in p.entries)
          if (e.key != 'id') e.key: e.value,
      });
    }
    final api = HubApi(
      Uri.parse('http://hub.test'),
      token: 'gone',
      client: MockClient((req) async {
        calls.add(req.url.path);
        return http.Response('{"error":"unauthorized"}', 401, headers: {'content-type': 'application/json'});
      }),
    );
    addTearDown(api.close);
    final h = await AppHarness.boot(
      tester,
      db: db,
      overrides: [
        initialSessionProvider.overrideWithValue(
          Session(mode: SessionMode.hub, hubUrl: 'http://hub.test', deviceId: 'd-hall', token: 'gone', role: role, admin: admin, deviceName: 'Hall display'),
        ),
        hubApiProvider.overrideWithValue(api),
        syncClientProvider.overrideWithValue(null),
      ],
    );
    await h.settle();
    for (var i = 0; i < 100; i++) {
      if (h.container.read(grownUpProvider).policyLoaded && h.container.read(profilesProvider).hasValue) break;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    h.container.read(hubUnpairedProvider.notifier).mark();
    await h.settle(5);
    return h;
  }

  Future<void> pumpUntil(WidgetTester tester, bool Function() done, {int tries = 150}) async {
    for (var i = 0; i < tries && !done(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  testWidgets('SPEC §9.2: a non-admin kitchen display pairs again with its local PIN while the revoked token would 401', (tester) async {
    final handle = tester.ensureSemantics();
    final calls = <String>[];
    final h = await boot(
      tester,
      role: DeviceRole.kitchen,
      profiles: [
        {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1), 'sort_key': 'a'},
      ],
      calls: calls,
    );
    expect(byId('screen.unpaired'), findsOneWidget);

    await tester.tap(byId('unpaired.pair'));
    await pumpUntil(tester, () => byId('grownup.sheet').evaluate().isNotEmpty);
    expect(byId('grownup.sheet'), findsOneWidget);
    for (final d in '2468'.split('')) {
      await tester.tap(byId('pin.key.$d'));
      await h.settle(1);
    }
    await tester.tap(byId('pin.key.ok'));
    await pumpUntil(tester, () => byId('screen.onboarding').evaluate().isNotEmpty);

    expect(byId('screen.onboarding'), findsOneWidget, reason: 'local PIN verification must not dead-end on the revoked token');
    expect(calls, isNot(contains('/api/auth/unlock')), reason: 'pair-again never asks the revoked token to verify the PIN');
    final s = h.container.read(sessionProvider);
    expect(s.isReady, isFalse);
    expect(s.token, isNull, reason: 'the revoked token is dropped');
    expect(s.hubUrl, 'http://hub.test', reason: 'the pair-again form starts filled in');
    expect(h.container.read(hubUnpairedProvider), isFalse);
    expect(h.container.read(grownUpProvider).failures, 0);
    expect((await tester.runAsync(() => SyncStore(h.db).readRow('notes', 'n-local')))?['body'], 'local copy', reason: 'normal pair-again keeps the local copy until the Hub snapshot replaces it');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §9.2: a restricted display with no PIN hashes has a local hold-to-pair path instead of a dead-end PIN pad', (tester) async {
    final handle = tester.ensureSemantics();
    final calls = <String>[];
    final h = await boot(
      tester,
      role: DeviceRole.kidRoom,
      profiles: [
        {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'sort_key': 'a'},
      ],
      calls: calls,
    );
    expect(byId('screen.unpaired'), findsOneWidget);
    expect(byId('unpaired.pair'), findsNothing, reason: 'a restricted role must not be sent to a PIN pad it cannot pass');
    expect(byId('unpaired.hold'), findsOneWidget);

    final g = await tester.startGesture(tester.getCenter(byId('unpaired.hold')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3, milliseconds: 200));
    await g.up();
    await pumpUntil(tester, () => byId('screen.onboarding').evaluate().isNotEmpty);

    expect(byId('screen.onboarding'), findsOneWidget);
    expect(calls, isEmpty, reason: 'the local hold path makes no Hub call with the revoked token');
    final s = h.container.read(sessionProvider);
    expect(s.isReady, isFalse);
    expect(s.token, isNull);
    expect(s.hubUrl, 'http://hub.test');
    expect(await tester.runAsync(() => SyncStore(h.db).readRow('notes', 'n-local')), isNull, reason: 'the restricted hold path erases the local copy');
    await h.shutdown();
    handle.dispose();
  });
}
