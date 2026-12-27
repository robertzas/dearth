import 'dart:convert';

import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/env.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _FakeClock extends AppClock {
  _FakeClock(int ms) : _ms = ms, super(startAt: DateTime.fromMillisecondsSinceEpoch(ms));
  int _ms;
  @override
  DateTime now() => DateTime.fromMillisecondsSinceEpoch(_ms);
  @override
  int nowMs() => _ms;
}

class _Gate {
  _Gate(this.container, this.clock, this.db, this.calls);
  final ProviderContainer container;
  final _FakeClock clock;
  final DearthDb db;
  final List<String> calls;
}

Future<void> _waitProfiles(ProviderContainer c) async {
  final sub = c.listen(profilesProvider, (_, _) {});
  try {
    for (var i = 0; i < 200; i++) {
      if (c.read(profilesProvider).hasValue) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  } finally {
    sub.close();
  }
}

Future<void> _waitDevice(ProviderContainer c) async {
  final sub = c.listen(thisDeviceProvider, (_, _) {});
  try {
    for (var i = 0; i < 200; i++) {
      if (c.read(thisDeviceProvider).hasValue) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  } finally {
    sub.close();
  }
}

Future<_Gate> _boot({
  required Session session,
  required List<Map<String, Object?>> profiles,
  Map<String, Object?>? deviceRow,
  required int startMs,
  bool hubUnreachable = false,
  Set<String> hubRejectsPins = const {},
  int hubUntilDeltaMs = 90000,
}) async {
  final db = DearthDb(NativeDatabase.memory());
  addTearDown(db.close);
  final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
  for (final p in profiles) {
    final id = '${p['id']}';
    await seed.upsert('profiles', id, {
      for (final e in p.entries)
        if (e.key != 'id') e.key: e.value,
    });
  }
  if (deviceRow != null) {
    final id = '${deviceRow['id']}';
    await seed.upsert('devices', id, {
      for (final e in deviceRow.entries)
        if (e.key != 'id') e.key: e.value,
    });
  }
  final clock = _FakeClock(startMs);
  final calls = <String>[];
  final api = HubApi(
    Uri.parse('http://hub.test'),
    token: 't',
    client: MockClient((req) async {
      calls.add(req.url.path);
      if (hubUnreachable) throw Exception('offline');
      if (req.url.path == '/api/auth/unlock') {
        final body = jsonDecode(req.body) as Map<String, Object?>;
        if (hubRejectsPins.contains('${body['pin']}')) {
          return http.Response('{"error":"wrong_pin","message":"That PIN didn’t match"}', 403, headers: {'content-type': 'application/json'});
        }
        if (body['pin'] == '2468') {
          return http.Response(
            jsonEncode({'profileId': 'p-mom', 'proof': 'proof-1', 'untilMs': clock.nowMs() + hubUntilDeltaMs}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{"error":"wrong_pin"}', 403, headers: {'content-type': 'application/json'});
      }
      return http.Response('{}', 404);
    }),
  );
  addTearDown(api.close);
  final container = ProviderContainer(overrides: [
    dbProvider.overrideWithValue(db),
    nodeIdProvider.overrideWithValue('test'),
    envProvider.overrideWithValue(AppEnv(fakeNow: DateTime.fromMillisecondsSinceEpoch(startMs))),
    appClockProvider.overrideWithValue(clock),
    initialSessionProvider.overrideWithValue(session),
    hubApiProvider.overrideWithValue(api),
  ]);
  addTearDown(container.dispose);
  container.read(grownUpProvider); // keeps profiles alive (build listens)
  await _waitProfiles(container);
  if (deviceRow != null) {
    await _waitDevice(container);
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  return _Gate(container, clock, db, calls);
}

Session _hubSession(String role, {bool admin = false, String deviceId = 'd-display'}) => Session(
      mode: SessionMode.hub,
      hubUrl: 'http://hub.test',
      deviceId: deviceId,
      token: 't',
      role: role,
      admin: admin,
      deviceName: 'Display',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final now = DateTime.utc(2026, 12, 27, 12).millisecondsSinceEpoch;

  test('SEC-1: unlock uses the Hub untilMs, and touch never extends past proof expiry', () async {
    final gate = await _boot(
      session: _hubSession(DeviceRole.kitchen),
      profiles: [
        {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)},
      ],
      startMs: now,
    );
    final c = gate.container;
    expect(c.read(grownUpOpenProvider), isFalse);
    expect(c.read(grownUpProvider.notifier).isOpen, isFalse);
    expect(c.read(grownUpActorProvider), isNull);

    final ok = await c.read(grownUpProvider.notifier).unlock('2468');
    expect(ok, isTrue);
    final hubUntil = now + 90000;
    expect(c.read(grownUpProvider).proof, 'proof-1');
    expect(c.read(grownUpProvider).untilMs, hubUntil, reason: 'Hub-provided untilMs, not local now + 2 min');
    expect(c.read(grownUpOpenProvider), isTrue);
    expect(c.read(grownUpActorProvider), 'profile:p-mom#proof-1');

    gate.clock._ms += 30000;
    c.read(grownUpProvider.notifier).touch();
    expect(c.read(grownUpProvider).untilMs, hubUntil, reason: 'activity cannot extend a fixed Hub proof');
    expect(c.read(grownUpOpenProvider), isTrue);

    gate.clock._ms = hubUntil + 1;
    c.read(grownUpProvider.notifier).touch();
    expect(c.read(grownUpProvider).profileId, isNull);
    expect(c.read(grownUpProvider).proof, isNull);
    expect(c.read(grownUpOpenProvider), isFalse);
    expect(c.read(grownUpActorProvider), isNull);
  });

  test('SEC-1: offline local-PIN unlock fails closed on a non-admin Hub device; admin devices stay trusted', () async {
    final kitchen = await _boot(
      session: _hubSession(DeviceRole.kitchen),
      profiles: [
        {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)},
      ],
      startMs: now,
      hubUnreachable: true,
    );
    final ok = await kitchen.container.read(grownUpProvider.notifier).unlock('2468');
    expect(ok, isFalse, reason: 'no proof can be obtained offline');
    expect(kitchen.container.read(grownUpProvider).profileId, isNull);
    expect(kitchen.container.read(grownUpProvider).proof, isNull);
    expect(kitchen.container.read(grownUpProvider).failures, 0, reason: 'network outage is not a wrong PIN');
    expect(kitchen.container.read(grownUpOpenProvider), isFalse);
    expect(kitchen.container.read(grownUpActorProvider), isNull);

    final admin = await _boot(
      session: _hubSession(DeviceRole.kitchen, admin: true),
      profiles: [
        {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)},
      ],
      startMs: now,
      hubUnreachable: true,
    );
    expect(await admin.container.read(grownUpProvider.notifier).unlock('2468'), isTrue);
    expect(admin.container.read(grownUpProvider).proof, isNull);
    expect(admin.container.read(grownUpProvider).untilMs, now + GrownUpController.unlockFor.inMilliseconds);
    expect(admin.container.read(grownUpActorProvider), 'profile:p-mom');
    expect(admin.container.read(grownUpOpenProvider), isTrue);
  });

  test('SEC-1: personal device owner and no-PIN household act without a Hub proof', () async {
    final personal = await _boot(
      session: _hubSession(DeviceRole.personal, deviceId: 'd-phone'),
      profiles: [
        {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)},
        {'id': 'p-dad', 'name': 'Dad', 'role': ProfileRole.adult, 'pin_hash': hashPin('1357', iterations: 1)},
      ],
      deviceRow: {'id': 'd-phone', 'role': DeviceRole.personal, 'owner_profile_id': 'p-mom'},
      startMs: now,
      hubUnreachable: true,
    );
    expect(personal.container.read(grownUpOpenProvider), isTrue);
    expect(personal.container.read(grownUpUnlockedProvider), isTrue);
    expect(personal.container.read(grownUpActorProvider), 'profile:p-mom');
    expect(personal.calls, isEmpty, reason: 'no unlock call needed for the owner');

    final noPin = await _boot(
      session: _hubSession(DeviceRole.kitchen),
      profiles: [
        {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'sort_key': 'a'},
        {'id': 'p-dad', 'name': 'Dad', 'role': ProfileRole.adult, 'sort_key': 'b'},
      ],
      startMs: now,
      hubUnreachable: true,
    );
    expect(noPin.container.read(pinsConfiguredProvider).requireValue, isFalse);
    expect(noPin.container.read(grownUpOpenProvider), isTrue);
    expect(noPin.container.read(grownUpUnlockedProvider), isNull);
    expect(noPin.container.read(grownUpActorProvider), 'profile:p-mom');
    expect(noPin.container.read(grownUpProvider.notifier).isOpen, isTrue);
  });

  test('SEC-2/SEC-3: kid-room and custom gates fail closed with withheld or stale hashes and verify only via the Hub', () async {
    for (final role in [DeviceRole.kidRoom, DeviceRole.custom]) {
      // Withheld hashes look like "no PIN" if you infer from hashes: still locked.
      final withheld = await _boot(
        session: _hubSession(role),
        profiles: [
          {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult},
        ],
        startMs: now,
      );
      expect(withheld.container.read(pinsConfiguredProvider).requireValue, isTrue, reason: '$role treats PIN as required');
      expect(withheld.container.read(grownUpOpenProvider), isFalse, reason: '$role gate is closed');
      expect(withheld.container.read(grownUpUnlockedProvider), isFalse, reason: '$role lock state is never "no PINs"');
      expect(withheld.container.read(grownUpActorProvider), isNull, reason: '$role has no unproven actor');
      expect(withheld.container.read(grownUpProvider.notifier).isOpen, isFalse);

      // A stale local hash on an upgraded replica is ignored: verification is Hub-only.
      final stale = await _boot(
        session: _hubSession(role),
        profiles: [
          {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)},
        ],
        startMs: now,
        hubRejectsPins: {'2468'},
      );
      expect(stale.container.read(pinsConfiguredProvider).requireValue, isTrue);
      expect(stale.container.read(grownUpOpenProvider), isFalse);
      expect(await stale.container.read(grownUpProvider.notifier).unlock('2468'), isFalse);
      expect(stale.calls, contains('/api/auth/unlock'), reason: '$role uses the Hub verifier even with a local stale hash');
      expect(stale.container.read(grownUpOpenProvider), isFalse);
      expect(stale.container.read(grownUpActorProvider), isNull);

      // Offline never opens a kid-room/custom gate.
      final offline = await _boot(
        session: _hubSession(role),
        profiles: [
          {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)},
        ],
        startMs: now,
        hubUnreachable: true,
      );
      expect(await offline.container.read(grownUpProvider.notifier).unlock('2468'), isFalse);
      expect(offline.container.read(grownUpOpenProvider), isFalse);

      // The Hub verifies the PIN and mints a proof; that opens the gate.
      final unlocked = await _boot(
        session: _hubSession(role),
        profiles: [
          {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult},
        ],
        startMs: now,
      );
      expect(await unlocked.container.read(grownUpProvider.notifier).unlock('2468'), isTrue);
      expect(unlocked.container.read(grownUpProvider).proof, 'proof-1');
      expect(unlocked.container.read(grownUpOpenProvider), isTrue);
      expect(unlocked.container.read(grownUpUnlockedProvider), isTrue);
      expect(unlocked.container.read(grownUpActorProvider), 'profile:p-mom#proof-1');
    }
  });

  test('GrownUpController: restored lockout failures are not clobbered by a newer attempt', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    await db.kvSet('grownup.lockout', jsonEncode({'failures': 4, 'lockedUntilMs': 0}));
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)});
    final clock = _FakeClock(now);
    final api = HubApi(Uri.parse('http://hub.test'), token: 't', client: MockClient((_) async => throw Exception('offline')));
    addTearDown(api.close);
    final c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('test'),
      envProvider.overrideWithValue(AppEnv(fakeNow: DateTime.fromMillisecondsSinceEpoch(now))),
      appClockProvider.overrideWithValue(clock),
      initialSessionProvider.overrideWithValue(_hubSession(DeviceRole.kitchen)),
      hubApiProvider.overrideWithValue(api),
    ]);
    addTearDown(c.dispose);
    expect(c.read(grownUpProvider).failures, 0);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(c.read(grownUpProvider).failures, 4);
    // The fifth wrong attempt locks out; the stale restore cannot undo it.
    expect(await c.read(grownUpProvider.notifier).unlock('0000'), isFalse);
    expect(c.read(grownUpProvider).lockedUntilMs, now + GrownUpController.lockout.inMilliseconds);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c.read(grownUpProvider).lockedUntilMs, now + GrownUpController.lockout.inMilliseconds);
  });
}
