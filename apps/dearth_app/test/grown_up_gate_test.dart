import 'dart:async';
import 'dart:convert';

import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/env.dart';
import 'package:dearth_app/core/pictures/picture_store.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/core/sync/sync_client.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show ApplyInterceptor, BatchedStatements, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Holds or fails the grown-up policy kv read so loading/error states can be
/// tested deterministically.
class _KvProbe extends QueryInterceptor {
  bool hold = false;
  bool fail = false;
  bool failDelete = false;
  bool failProfiles = false;
  Completer<void>? entered;
  Completer<void>? gate;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    if (failProfiles && statement.contains('profiles')) {
      throw StateError('profiles unreadable');
    }
    if (statement.contains('kv_entries')) {
      if (fail) throw StateError('policy kv unreadable');
      if (hold) {
        if (entered != null && !entered!.isCompleted) entered!.complete();
        await gate!.future;
      }
    }
    return super.runSelect(executor, statement, args);
  }

  @override
  Future<int> runDelete(QueryExecutor executor, String statement, List<Object?> args) {
    if (failDelete &&
        statement.contains('kv_entries') &&
        args.any((a) => a == 'grownup.pinResetRequired' || a == 'grownup.pinResetConfirmed')) {
      throw StateError('kv delete failed');
    }
    return super.runDelete(executor, statement, args);
  }

  @override
  Future<void> runBatched(QueryExecutor executor, BatchedStatements statements) {
    if (failDelete &&
        statements.arguments.any((a) => a.arguments.contains('grownup.pinResetRequired')) &&
        statements.statements.any((sql) => sql.contains('DELETE FROM kv_entries'))) {
      throw StateError('kv delete failed');
    }
    return super.runBatched(executor, statements);
  }
}

/// A sync client whose restore barrier can be switched/failed deterministically
/// without a real Hub.
class _RefreshingSyncClient extends SyncClient {
  _RefreshingSyncClient(DearthDb db, {this.onRefresh})
      : super(
          db: db,
          store: SyncStore(db),
          clock: HlcClock('sync'),
          api: HubApi(Uri.parse('http://hub.test')),
          token: 't',
          appVersion: 'test',
          platform: 'test',
        );
  final void Function()? onRefresh;
  int refreshes = 0;

  @override
  Future<bool> refreshFromHub({Duration timeout = const Duration(seconds: 15)}) async {
    refreshes++;
    onRefresh?.call();
    return true;
  }
}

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
  int? hubNowMs,
  int hubTtlMs = 90000,
  int unlockDelayMs = 0,
  bool hubUnreachable = false,
  bool hubUnauthorized = false,
  bool oldHub = false,
  Set<String> hubRejectsPins = const {},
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
        if (hubUnauthorized) return http.Response('{"error":"unauthorized"}', 401, headers: {'content-type': 'application/json'});
        if (oldHub) return http.Response('{"error":"not_found"}', 404, headers: {'content-type': 'application/json'});
        final body = jsonDecode(req.body) as Map<String, Object?>;
        if (hubRejectsPins.contains('${body['pin']}')) {
          return http.Response('{"error":"wrong_pin","message":"That PIN didn’t match"}', 403, headers: {'content-type': 'application/json'});
        }
        if (body['pin'] == '2468') {
          if (unlockDelayMs > 0) clock._ms += unlockDelayMs;
          final hubNow = hubNowMs ?? startMs;
          return http.Response(
            jsonEncode({'profileId': 'p-mom', 'proof': 'proof-1', 'untilMs': hubNow + hubTtlMs, 'nowMs': hubNow, 'ttlMs': hubTtlMs}),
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

  test('SEC-1: unlock converts the Hub proof TTL to a local deadline, and touch never extends past it', () async {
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
    final localUntil = now + 90000 - GrownUpController.proofSafetyMargin.inMilliseconds;
    expect(c.read(grownUpProvider).proof, 'proof-1');
    expect(c.read(grownUpProvider).untilMs, localUntil, reason: 'local deadline from Hub TTL, bounded by unlockFor and safety margin');
    expect(c.read(grownUpOpenProvider), isTrue);
    expect(c.read(grownUpActorProvider), 'profile:p-mom#proof-1');

    gate.clock._ms += 30000;
    c.read(grownUpProvider.notifier).touch();
    expect(c.read(grownUpProvider).untilMs, localUntil, reason: 'activity cannot extend a fixed Hub proof');
    expect(c.read(grownUpOpenProvider), isTrue);

    gate.clock._ms = localUntil + 1;
    c.read(grownUpProvider.notifier).touch();
    expect(c.read(grownUpProvider).profileId, isNull);
    expect(c.read(grownUpProvider).proof, isNull);
    expect(c.read(grownUpOpenProvider), isFalse);
    expect(c.read(grownUpActorProvider), isNull);
  });

  test('SEC-1/P2: proof TTL deadline subtracts unlock request latency and fails closed when already expired', () async {
    const latencyMs = 5000;
    final gate = await _boot(
      session: _hubSession(DeviceRole.kitchen),
      profiles: [
        {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)},
      ],
      startMs: now,
      unlockDelayMs: latencyMs,
    );
    final c = gate.container;
    expect(await c.read(grownUpProvider.notifier).unlock('2468'), isTrue);
    final localUntil = now + 90000 - GrownUpController.proofSafetyMargin.inMilliseconds;
    expect(c.read(grownUpProvider).untilMs, localUntil, reason: 'deadline counts from request start, not response receipt');
    expect(c.read(grownUpProvider).untilMs, lessThanOrEqualTo(now + latencyMs + 90000 - GrownUpController.proofSafetyMargin.inMilliseconds));

    // A response slower than the proof lifetime (minus the margin) cannot
    // leave the local gate open at all.
    final expired = await _boot(
      session: _hubSession(DeviceRole.kitchen),
      profiles: [
        {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)},
      ],
      startMs: now,
      unlockDelayMs: 90000,
    );
    expect(await expired.container.read(grownUpProvider.notifier).unlock('2468'), isFalse);
    expect(expired.container.read(grownUpProvider).profileId, isNull);
    expect(expired.container.read(grownUpOpenProvider), isFalse);
  });

  test('SEC-1/P3: proof unlock works with the device clock ±5 min skewed from the Hub and expires locally on time', () async {
    const skewMs = 5 * 60 * 1000;
    final profiles = [
      {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)},
    ];

    // Device clock 5 minutes AHEAD of the Hub: the absolute Hub untilMs would
    // look already expired; the relative TTL must still unlock.
    final ahead = await _boot(session: _hubSession(DeviceRole.kitchen), profiles: profiles, startMs: now + skewMs, hubNowMs: now);
    expect(ahead.container.read(grownUpOpenProvider), isFalse);
    expect(await ahead.container.read(grownUpProvider.notifier).unlock('2468'), isTrue, reason: 'device clock ahead keeps working');
    final aheadUntil = now + skewMs + 90000 - GrownUpController.proofSafetyMargin.inMilliseconds;
    expect(ahead.container.read(grownUpProvider).untilMs, aheadUntil);
    expect(ahead.container.read(grownUpOpenProvider), isTrue);
    ahead.clock._ms += 30000;
    ahead.container.read(grownUpProvider.notifier).touch();
    expect(ahead.container.read(grownUpProvider).untilMs, aheadUntil, reason: 'touch cannot extend a proof');
    ahead.clock._ms = aheadUntil + 1;
    ahead.container.read(grownUpProvider.notifier).touch();
    expect(ahead.container.read(grownUpOpenProvider), isFalse);

    // Device clock 5 minutes BEHIND the Hub: the absolute Hub untilMs would
    // stay open ~6.5 minutes too long; the local TTL deadline closes on time.
    final behind = await _boot(session: _hubSession(DeviceRole.kitchen), profiles: profiles, startMs: now - skewMs, hubNowMs: now);
    expect(await behind.container.read(grownUpProvider.notifier).unlock('2468'), isTrue, reason: 'device clock behind keeps working');
    final behindUntil = now - skewMs + 90000 - GrownUpController.proofSafetyMargin.inMilliseconds;
    expect(behind.container.read(grownUpProvider).untilMs, behindUntil);
    expect(behind.container.read(grownUpOpenProvider), isTrue);
    behind.clock._ms = behindUntil + 1;
    behind.container.read(grownUpProvider.notifier).touch();
    expect(behind.container.read(grownUpProvider).profileId, isNull);
    expect(behind.container.read(grownUpOpenProvider), isFalse);
    expect(behind.container.read(grownUpActorProvider), isNull);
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

  test('SEC-1: a 401 from the Hub unlock is Hub-unavailable (not a wrong PIN), and pair-again verifies locally', () async {
    final gate = await _boot(
      session: _hubSession(DeviceRole.kitchen),
      profiles: [
        {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)},
      ],
      startMs: now,
      hubUnauthorized: true,
    );
    final c = gate.container;
    final ok = await c.read(grownUpProvider.notifier).unlock('2468');
    expect(ok, isFalse, reason: 'the revoked token cannot mint a proof for a non-admin display');
    expect(c.read(grownUpProvider).failures, 0, reason: '401 is not a wrong PIN');
    expect(c.read(grownUpProvider).lockedUntilMs, 0);
    expect(c.read(grownUpProvider.notifier).unlockError, contains('reach the Hub'));
    expect(c.read(grownUpOpenProvider), isFalse);

    expect(await c.read(grownUpProvider.notifier).unlockForPairAgain('2468'), isTrue, reason: 'pair-again accepts the local hash without a Hub call');
    expect(c.read(grownUpProvider).proof, isNull);
    expect(c.read(grownUpProvider).failures, 0);
    expect(await c.read(grownUpProvider.notifier).unlockForPairAgain('0000'), isFalse);
    expect(c.read(grownUpProvider).failures, 1, reason: 'local pair-again wrong PIN still counts');
  });

  test('P1 rollout: an older Hub without /api/auth/unlock accepts a local PIN match on non-kid displays, never on kid/custom, and offline explains the Hub', () async {
    final profiles = [
      {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)},
    ];
    final oldKitchen = await _boot(
      session: _hubSession(DeviceRole.kitchen),
      profiles: profiles,
      startMs: now,
      oldHub: true,
    );
    expect(await oldKitchen.container.read(grownUpProvider.notifier).unlock('2468'), isTrue);
    expect(oldKitchen.calls, contains('/api/auth/unlock'));
    expect(oldKitchen.container.read(grownUpProvider).proof, isNull);
    expect(oldKitchen.container.read(grownUpOpenProvider), isTrue);
    expect(oldKitchen.container.read(grownUpActorProvider), 'profile:p-mom');
    expect(oldKitchen.container.read(grownUpProvider).failures, 0);

    for (final role in [DeviceRole.kidRoom, DeviceRole.custom]) {
      final oldRestricted = await _boot(
        session: _hubSession(role),
        profiles: profiles,
        startMs: now,
        oldHub: true,
      );
      expect(await oldRestricted.container.read(grownUpProvider.notifier).unlock('2468'), isFalse, reason: '$role stays closed on an old Hub');
      expect(oldRestricted.container.read(grownUpOpenProvider), isFalse);
      expect(oldRestricted.container.read(grownUpProvider.notifier).unlockError, contains('Update the Hub'));
    }

    final unreachable = await _boot(
      session: _hubSession(DeviceRole.personal, deviceId: 'd-phone'),
      profiles: profiles,
      startMs: now,
      hubUnreachable: true,
    );
    expect(await unreachable.container.read(grownUpProvider.notifier).unlock('2468'), isFalse);
    expect(unreachable.container.read(grownUpProvider).failures, 0);
    expect(unreachable.container.read(grownUpProvider.notifier).unlockError, contains('reach the Hub'));
  });

  test('SEC-1: personal devices work online via a Hub proof and fail closed offline; no-PIN households stay open', () async {
    final personal = await _boot(
      session: _hubSession(DeviceRole.personal, deviceId: 'd-phone'),
      profiles: [
        {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)},
        {'id': 'p-dad', 'name': 'Dad', 'role': ProfileRole.adult, 'pin_hash': hashPin('1357', iterations: 1)},
      ],
      deviceRow: {'id': 'd-phone', 'role': DeviceRole.personal, 'owner_profile_id': 'p-mom'},
      startMs: now,
    );
    expect(personal.container.read(grownUpOpenProvider), isFalse, reason: 'owner_profile_id is not an automatic open');
    expect(personal.container.read(grownUpActorProvider), isNull);
    expect(await personal.container.read(grownUpProvider.notifier).unlock('2468'), isTrue);
    expect(personal.calls, contains('/api/auth/unlock'));
    expect(personal.container.read(grownUpProvider).proof, 'proof-1');
    expect(personal.container.read(grownUpOpenProvider), isTrue);
    expect(personal.container.read(grownUpActorProvider), 'profile:p-mom#proof-1');

    final offline = await _boot(
      session: _hubSession(DeviceRole.personal, deviceId: 'd-phone'),
      profiles: [
        {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)},
      ],
      deviceRow: {'id': 'd-phone', 'role': DeviceRole.personal, 'owner_profile_id': 'p-mom'},
      startMs: now,
      hubUnreachable: true,
    );
    expect(offline.container.read(grownUpOpenProvider), isFalse);
    expect(await offline.container.read(grownUpProvider.notifier).unlock('2468'), isFalse, reason: 'a personal device with a PIN needs a Hub proof');
    expect(offline.container.read(grownUpProvider).profileId, isNull);
    expect(offline.container.read(grownUpProvider).proof, isNull);
    expect(offline.container.read(grownUpProvider).failures, 0, reason: 'network outage is not a wrong PIN');
    expect(offline.container.read(grownUpActorProvider), isNull);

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

  ProviderContainer plainContainer(DearthDb db, _FakeClock clock, {List<Override> overrides = const []}) {
    final c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('test'),
      envProvider.overrideWithValue(AppEnv(fakeNow: DateTime.fromMillisecondsSinceEpoch(clock.nowMs()))),
      appClockProvider.overrideWithValue(clock),
      ...overrides,
    ]);
    addTearDown(c.dispose);
    c.read(grownUpProvider);
    // As in the app, profiles and the gate stay alive across changes.
    final sub = c.listen(profilesProvider, (_, _) {});
    addTearDown(sub.close);
    final open = c.listen(grownUpOpenProvider, (_, _) {});
    addTearDown(open.close);
    return c;
  }

  test('OPS-9: persisted pinResetRequired gates isOpen/unlock; setNewPinAfterRestore sets the first active adult PIN and clears it', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    await db.kvSet('grownup.pinResetRequired', '1');
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'sort_key': 'a'});
    await seed.upsert('profiles', 'p-ava', {'name': 'Ava', 'role': ProfileRole.child, 'sort_key': 'b'});
    await seed.upsert('profiles', 'p-placeholder', {'name': 'Placeholder', 'role': ProfileRole.adult, 'deleted': true, 'sort_key': '0'});
    final clock = _FakeClock(now);
    final c = plainContainer(db, clock);
    await _waitProfiles(c);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(c.read(grownUpProvider).pinResetRequired, isTrue);
    expect(c.read(grownUpProvider.notifier).isOpen, isFalse);
    expect(c.read(grownUpOpenProvider), isFalse);
    expect(c.read(grownUpUnlockedProvider), isFalse);
    expect(c.read(grownUpActorProvider), isNull);
    expect(await c.read(grownUpProvider.notifier).unlock('2468'), isFalse);

    expect(await c.read(grownUpProvider.notifier).setNewPinAfterRestore('12'), isFalse);
    expect(c.read(grownUpProvider).pinResetRequired, isTrue);
    expect(await c.read(grownUpProvider.notifier).setNewPinAfterRestore('1357'), isTrue);
    expect(await db.kvGet('grownup.pinResetRequired'), isNull);
    expect(c.read(grownUpProvider).pinResetRequired, isFalse);
    expect(c.read(grownUpProvider).profileId, isNull, reason: 'the gate stays locked until the new PIN is entered');
    final mom = await (db.select(db.profiles)..where((p) => p.id.equals('p-mom'))).getSingle();
    expect(verifyPin('1357', mom.pinHash), isTrue, reason: 'PIN written to the first active adult, not the deleted placeholder');
    for (var i = 0; i < 200; i++) {
      final people = c.read(profilesProvider).value ?? const <Profile>[];
      if (people.any((p) => p.id == 'p-mom' && p.pinHash != null)) break;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(c.read(grownUpOpenProvider), isFalse);
    expect(await c.read(grownUpProvider.notifier).unlock('1357'), isTrue);
    expect(c.read(grownUpOpenProvider), isTrue);
    expect(c.read(grownUpActorProvider), 'profile:p-mom');
  });

  test('OPS-9: setNewPinAfterRestore returns false when there is no active adult and clearPinResetRequired rolls back', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    await db.kvSet('grownup.pinResetRequired', '1');
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-ava', {'name': 'Ava', 'role': ProfileRole.child});
    final clock = _FakeClock(now);
    final c = plainContainer(db, clock);
    await _waitProfiles(c);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(await c.read(grownUpProvider.notifier).setNewPinAfterRestore('2468'), isFalse);
    expect(c.read(grownUpProvider).pinResetRequired, isTrue);
    expect(await db.kvGet('grownup.pinResetRequired'), '1');
    final ava = await (db.select(db.profiles)..where((p) => p.id.equals('p-ava'))).getSingle();
    expect(ava.pinHash, isNull);

    await c.read(grownUpProvider.notifier).clearPinResetRequired();
    expect(c.read(grownUpProvider).pinResetRequired, isFalse);
    expect(c.read(grownUpProvider).policyLoaded, isTrue);
    expect(await db.kvGet('grownup.pinResetRequired'), isNull);
    expect(await c.read(grownUpProvider.notifier).setNewPinAfterRestore('2468'), isFalse, reason: 'no confirmed restore reset remains');
  });

  test('OPS-9: requirePinReset clears an unlocked actor and timer', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)});
    final clock = _FakeClock(now);
    final c = plainContainer(db, clock);
    await _waitProfiles(c);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(await c.read(grownUpProvider.notifier).unlock('2468'), isTrue);
    expect(c.read(grownUpOpenProvider), isTrue);
    expect(c.read(grownUpActorProvider), 'profile:p-mom');

    await c.read(grownUpProvider.notifier).requirePinReset();
    expect(c.read(grownUpProvider).pinResetRequired, isTrue);
    expect(c.read(grownUpProvider).profileId, isNull);
    expect(c.read(grownUpProvider).proof, isNull);
    expect(c.read(grownUpOpenProvider), isFalse);
    expect(c.read(grownUpUnlockedProvider), isFalse);
    expect(c.read(grownUpActorProvider), isNull);
    expect(c.read(grownUpProvider.notifier).isOpen, isFalse);
    expect(await db.kvGet('grownup.pinResetRequired'), '1');
    // The timer was cancelled: time passing does not resurrect anything.
    clock._ms += GrownUpController.unlockFor.inMilliseconds + 1000;
    expect(c.read(grownUpOpenProvider), isFalse);

    // An active adult already has a PIN: the restore reset must not overwrite
    // it without proof, and rollback removes the flag.
    expect(await c.read(grownUpProvider.notifier).setNewPinAfterRestore('1357'), isFalse);
    expect(c.read(grownUpProvider).pinResetRequired, isTrue);
    final mom = await (db.select(db.profiles)..where((p) => p.id.equals('p-mom'))).getSingle();
    expect(verifyPin('2468', mom.pinHash!), isTrue, reason: 'existing PIN unchanged');
    await c.read(grownUpProvider.notifier).clearPinResetRequired();
    expect(c.read(grownUpProvider).pinResetRequired, isFalse);
    expect(await db.kvGet('grownup.pinResetRequired'), isNull);
    expect(await c.read(grownUpProvider.notifier).unlock('2468'), isTrue);
  });

  test('SEC-1: resetting into a new household with the same profile id does not inherit the old unlock', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1), 'sort_key': 'a'});
    final clock = _FakeClock(now);
    final c = plainContainer(db, clock, overrides: [
      pictureStoreProvider.overrideWithValue(null),
      initialSessionProvider.overrideWithValue(const Session(mode: SessionMode.demo, admin: true, deviceName: 'Display')),
    ]);
    await c.read(grownUpProvider.notifier).ready;
    await _waitProfiles(c);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(await c.read(grownUpProvider.notifier).unlock('2468'), isTrue);
    expect(c.read(grownUpOpenProvider), isTrue);

    await c.read(sessionProvider.notifier).reset();
    expect(c.read(sessionProvider).mode, SessionMode.none);
    final next = Mutator(store: SyncStore(db), clock: HlcClock('new'), sink: (_) async {});
    await next.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('1357', iterations: 1), 'sort_key': 'a'});
    await c.read(sessionProvider.notifier).set(const Session(mode: SessionMode.demo, admin: true, deviceName: 'Display'));
    final profilesSub = c.listen(profilesProvider, (_, _) {});
    addTearDown(profilesSub.close);
    for (var i = 0; i < 200; i++) {
      final people = c.read(profilesProvider).value ?? const <Profile>[];
      if (people.any((p) => p.id == 'p-mom' && p.pinHash != null && verifyPin('1357', p.pinHash!))) break;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final g = c.read(grownUpProvider);
    expect(g.profileId, isNull, reason: 'same profile id in a new household must not inherit the old unlock');
    expect(g.proof, isNull);
    expect(c.read(grownUpOpenProvider), isFalse);
    expect(await c.read(grownUpProvider.notifier).unlock('2468'), isFalse);
    expect(await c.read(grownUpProvider.notifier).unlock('1357'), isTrue);
  });

  test('OPS-9/SEC-1: resetting to a new session clears an old PIN-reset requirement and lockout', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    await db.kvSet('grownup.pinResetRequired', '1');
    await db.kvSet('grownup.pinResetConfirmed', '1');
    await db.kvSet('grownup.lockout', jsonEncode({'failures': 4, 'lockedUntilMs': now + 30000}));
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'sort_key': 'a'});
    final c = plainContainer(db, _FakeClock(now), overrides: [
      pictureStoreProvider.overrideWithValue(null),
      initialSessionProvider.overrideWithValue(const Session(mode: SessionMode.demo, admin: true, deviceName: 'Display')),
    ]);
    await c.read(grownUpProvider.notifier).ready;
    await _waitProfiles(c);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c.read(grownUpProvider).pinResetRequired, isTrue);
    expect(c.read(grownUpProvider).lockedUntilMs, now + 30000);
    expect(c.read(grownUpProvider).failures, 4);

    await c.read(sessionProvider.notifier).startDemo();
    expect(c.read(sessionProvider).mode, SessionMode.demo);
    final g = c.read(grownUpProvider);
    expect(g.pinResetRequired, isFalse, reason: 'the old household’s restore gate is cleared');
    expect(g.pinResetConfirmed, isFalse);
    expect(g.lockedUntilMs, 0);
    expect(g.failures, 0);
    expect(g.profileId, isNull);
    expect(await db.kvGet('grownup.pinResetRequired'), isNull);
    expect(await db.kvGet('grownup.pinResetConfirmed'), isNull);
    expect(await db.kvGet('grownup.lockout'), isNull);
  });

  test('OPS-9/P3: policy loading fails closed without pinResetRequired and a concurrent lock cannot force a reset', () async {
    final probe = _KvProbe()
      ..hold = true
      ..entered = Completer<void>()
      ..gate = Completer<void>();
    final db = DearthDb(NativeDatabase.memory().interceptWith(probe));
    addTearDown(db.close);
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)});
    final clock = _FakeClock(now);
    final c = plainContainer(db, clock);
    await probe.entered!.future.timeout(const Duration(seconds: 2));
    expect(c.read(grownUpProvider).policyLoaded, isFalse);
    expect(c.read(grownUpProvider).pinResetRequired, isFalse, reason: 'loading is not a confirmed restore');
    expect(c.read(grownUpProvider.notifier).isOpen, isFalse);
    expect(c.read(grownUpOpenProvider), isFalse);
    expect(c.read(grownUpActorProvider), isNull);
    expect(await c.read(grownUpProvider.notifier).ensureOpen(timeout: const Duration(milliseconds: 20)), isFalse);
    expect(await c.read(grownUpProvider.notifier).setNewPinAfterRestore('9999'), isFalse, reason: 'cannot set a PIN while policy is unknown');

    c.read(grownUpProvider.notifier).lock();
    probe.gate!.complete();
    await c.read(grownUpProvider.notifier).ready;
    await _waitProfiles(c);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c.read(grownUpProvider).policyLoaded, isTrue);
    expect(c.read(grownUpProvider).pinResetRequired, isFalse, reason: 'a lock during load does not invent a restore');
    expect(c.read(grownUpProvider.notifier).isOpen, isFalse, reason: 'the adult PIN still gates Settings');
    expect(await c.read(grownUpProvider.notifier).setNewPinAfterRestore('9999'), isFalse);
    final mom = await (db.select(db.profiles)..where((p) => p.id.equals('p-mom'))).getSingle();
    expect(verifyPin('2468', mom.pinHash!), isTrue, reason: 'PIN hash unchanged');
  });

  test('OPS-9/P1: unreadable policy storage fails closed with policyError and retry recovers', () async {
    final probe = _KvProbe()..fail = true;
    final db = DearthDb(NativeDatabase.memory().interceptWith(probe));
    addTearDown(db.close);
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)});
    final clock = _FakeClock(now);
    final c = plainContainer(db, clock);
    await c.read(grownUpProvider.notifier).ready;
    await _waitProfiles(c);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c.read(grownUpProvider).policyLoaded, isTrue);
    expect(c.read(grownUpProvider).policyError, isTrue);
    expect(c.read(grownUpProvider).pinResetRequired, isFalse, reason: 'a kv read error is not a restore');
    expect(c.read(grownUpProvider.notifier).isOpen, isFalse, reason: 'unknown policy fails closed');
    expect(c.read(grownUpOpenProvider), isFalse);
    expect(c.read(grownUpUnlockedProvider), isFalse);
    expect(c.read(grownUpActorProvider), isNull);
    expect(await c.read(grownUpProvider.notifier).unlock('2468'), isFalse);
    expect(await c.read(grownUpProvider.notifier).setNewPinAfterRestore('9999'), isFalse);
    expect(c.read(grownUpProvider).failures, 0, reason: 'policy error is not a wrong PIN');
    final mom = await (db.select(db.profiles)..where((p) => p.id.equals('p-mom'))).getSingle();
    expect(verifyPin('2468', mom.pinHash!), isTrue);

    // Recovery: retry the policy read once storage works again.
    probe.fail = false;
    await c.read(grownUpProvider.notifier).retryPolicy();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c.read(grownUpProvider).policyLoaded, isTrue);
    expect(c.read(grownUpProvider).policyError, isFalse);
    expect(c.read(grownUpProvider).pinResetRequired, isFalse);
    expect(c.read(grownUpProvider.notifier).isOpen, isFalse, reason: 'adult PIN still gates');
    expect(await c.read(grownUpProvider.notifier).unlock('2468'), isTrue);

    // A PIN-less household with a persisted restore flag also fails closed on
    // an unreadable policy store, never opening by the no-PIN rule.
    final flagProbe = _KvProbe()..fail = true;
    final flagDb = DearthDb(NativeDatabase.memory().interceptWith(flagProbe));
    addTearDown(flagDb.close);
    await flagDb.kvSet('grownup.pinResetRequired', '1');
    final seedNoPin = Mutator(store: SyncStore(flagDb), clock: HlcClock('seed'), sink: (_) async {});
    await seedNoPin.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult});
    final noPin = plainContainer(flagDb, _FakeClock(now));
    await noPin.read(grownUpProvider.notifier).ready;
    await _waitProfiles(noPin);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(noPin.read(grownUpProvider).policyLoaded, isTrue);
    expect(noPin.read(grownUpProvider).policyError, isTrue);
    expect(noPin.read(grownUpProvider).pinResetRequired, isFalse, reason: 'unreadable policy is not a confirmed restore');
    expect(noPin.read(grownUpProvider.notifier).isOpen, isFalse, reason: 'no-PIN household must not open while policy is unknown');
    expect(noPin.read(grownUpOpenProvider), isFalse);
    expect(noPin.read(grownUpUnlockedProvider), isFalse);
    expect(noPin.read(grownUpActorProvider), isNull);
    expect(await noPin.read(grownUpProvider.notifier).unlock('2468'), isFalse);
    expect(await noPin.read(grownUpProvider.notifier).setNewPinAfterRestore('2468'), isFalse);

    flagProbe.fail = false;
    await noPin.read(grownUpProvider.notifier).retryPolicy();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(noPin.read(grownUpProvider).policyError, isFalse);
    expect(noPin.read(grownUpProvider).pinResetRequired, isTrue, reason: 'recovered policy shows the persisted restore gate');
    expect(noPin.read(grownUpOpenProvider), isFalse);
    expect(await noPin.read(grownUpProvider.notifier).setNewPinAfterRestore('2468'), isTrue);
    expect(noPin.read(grownUpProvider).pinResetRequired, isFalse);
  });

  test('OPS-9: setNewPinAfterRestore treats kvDelete failure as best effort after committing the PIN', () async {
    final probe = _KvProbe();
    final db = DearthDb(NativeDatabase.memory().interceptWith(probe));
    addTearDown(db.close);
    await db.kvSet('grownup.pinResetRequired', '1');
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult});
    final c = plainContainer(db, _FakeClock(now));
    await _waitProfiles(c);
    await c.read(grownUpProvider.notifier).ready;
    await Future<void>.delayed(const Duration(milliseconds: 10));
    probe.failDelete = true;
    expect(await c.read(grownUpProvider.notifier).setNewPinAfterRestore('2468'), isTrue);
    expect(c.read(grownUpProvider).pinResetRequired, isFalse);
    final mom = await (db.select(db.profiles)..where((p) => p.id.equals('p-mom'))).getSingle();
    expect(verifyPin('2468', mom.pinHash!), isTrue, reason: 'the PIN hash was committed before the kv cleanup');
    expect(await c.read(grownUpProvider.notifier).unlock('2468'), isTrue);
    expect(c.read(grownUpOpenProvider), isTrue);
  });

  test('OPS-9/P1: setNewPinAfterRestore refuses to overwrite an existing active adult PIN without a confirmed reset', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    await db.kvSet('grownup.pinResetRequired', '1');
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)});
    final c = plainContainer(db, _FakeClock(now));
    await c.read(grownUpProvider.notifier).ready;
    await _waitProfiles(c);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c.read(grownUpProvider).pinResetRequired, isTrue);
    expect(await c.read(grownUpProvider.notifier).setNewPinAfterRestore('1357'), isFalse);
    expect(c.read(grownUpProvider).pinResetRequired, isTrue);
    expect(await db.kvGet('grownup.pinResetRequired'), '1');
    final mom = await (db.select(db.profiles)..where((p) => p.id.equals('p-mom'))).getSingle();
    expect(verifyPin('2468', mom.pinHash!), isTrue);
    expect(verifyPin('1357', mom.pinHash!), isFalse);
  });

  test('OPS-9/SEC-1: deleting the unlocked adult profile drops the stale actor and relocks', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-placeholder', {'name': 'Placeholder', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1), 'sort_key': 'a'});
    await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('1357', iterations: 1), 'sort_key': 'b'});
    final clock = _FakeClock(now);
    final c = plainContainer(db, clock);
    await _waitProfiles(c);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(await c.read(grownUpProvider.notifier).unlock('2468'), isTrue);
    expect(c.read(grownUpOpenProvider), isTrue);
    expect(c.read(grownUpActorProvider), 'profile:p-placeholder');

    // A restore removes the fresh Solo placeholder while the old proof lives.
    await seed.upsert('profiles', 'p-placeholder', {'deleted': true});
    final sub = c.listen(profilesProvider, (_, _) {});
    addTearDown(sub.close);
    for (var i = 0; i < 200; i++) {
      final people = c.read(profilesProvider).value ?? const <Profile>[];
      if (people.every((p) => p.id != 'p-placeholder') && c.read(grownUpProvider).profileId == null) break;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(c.read(grownUpProvider).profileId, isNull, reason: 'stale actor is relocked');
    expect(c.read(grownUpProvider).pinResetRequired, isFalse, reason: 'lock keeps policy flags');
    expect(c.read(grownUpOpenProvider), isFalse);
    expect(c.read(grownUpUnlockedProvider), isFalse);
    expect(c.read(grownUpActorProvider), isNull);
  });

  Session soloSession() => const Session(
        mode: SessionMode.solo,
        hubUrl: 'http://127.0.0.1:8787',
        deviceId: 'd1',
        token: 't',
        admin: true,
        deviceName: 'Kitchen',
      );

  test('OPS-9/P1: restart with confirmed reset flag and an authoritative adult PIN resolves the stale flag and keeps the PIN gate', () async {
    final probe = _KvProbe();
    final db = DearthDb(NativeDatabase.memory().interceptWith(probe));
    addTearDown(db.close);
    await db.kvSet('grownup.pinResetRequired', '1');
    await db.kvSet('grownup.pinResetConfirmed', '1');
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)});
    final clock = _FakeClock(now);
    final client = _RefreshingSyncClient(db);
    addTearDown(client.api.close);
    final c = plainContainer(db, clock, overrides: [
      initialSessionProvider.overrideWithValue(soloSession()),
      syncClientProvider.overrideWithValue(client),
    ]);
    await c.read(grownUpProvider.notifier).ready;
    await _waitProfiles(c);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(client.refreshes, greaterThan(0));
    expect(c.read(grownUpProvider).policyError, isFalse);
    expect(c.read(grownUpProvider).pinResetRequired, isFalse, reason: 'stale confirmed flag resolved after verifying the authoritative PIN');
    expect(c.read(grownUpProvider).pinResetConfirmed, isFalse);
    expect(await db.kvGet('grownup.pinResetRequired'), isNull);
    expect(await db.kvGet('grownup.pinResetConfirmed'), isNull);
    expect(c.read(grownUpOpenProvider), isFalse, reason: 'the existing PIN still gates Settings');
    expect(await c.read(grownUpProvider.notifier).unlock('2468'), isTrue);
    expect(c.read(grownUpOpenProvider), isTrue);
  });

  test('OPS-9/P1: kv cleanup failure after setting the restore PIN recovers on restart instead of stranding the reset panel', () async {
    final probe = _KvProbe();
    final db = DearthDb(NativeDatabase.memory().interceptWith(probe));
    addTearDown(db.close);
    await db.kvSet('grownup.pinResetRequired', '1');
    await db.kvSet('grownup.pinResetConfirmed', '1');
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult});
    final clock = _FakeClock(now);
    final first = plainContainer(db, clock);
    await first.read(grownUpProvider.notifier).ready;
    await _waitProfiles(first);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    probe.failDelete = true;
    expect(await first.read(grownUpProvider.notifier).setNewPinAfterRestore('2468'), isTrue);
    expect(first.read(grownUpProvider).pinResetRequired, isFalse);
    expect(await db.kvGet('grownup.pinResetRequired'), '1', reason: 'the persisted cleanup failed');
    expect(await db.kvGet('grownup.pinResetConfirmed'), '1');
    expect(probe.failDelete, isTrue);
    final mom = await (db.select(db.profiles)..where((p) => p.id.equals('p-mom'))).getSingle();
    expect(verifyPin('2468', mom.pinHash!), isTrue);

    probe.failDelete = false;
    final client = _RefreshingSyncClient(db);
    addTearDown(client.api.close);
    final restarted = plainContainer(db, clock, overrides: [
      initialSessionProvider.overrideWithValue(soloSession()),
      syncClientProvider.overrideWithValue(client),
    ]);
    await restarted.read(grownUpProvider.notifier).ready;
    await _waitProfiles(restarted);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(restarted.read(grownUpProvider).pinResetRequired, isFalse, reason: 'crash leftover flag resolves once the authoritative adult PIN exists');
    expect(restarted.read(grownUpProvider).pinResetConfirmed, isFalse);
    expect(restarted.read(grownUpProvider).policyError, isFalse);
    expect(await db.kvGet('grownup.pinResetRequired'), isNull);
    expect(await db.kvGet('grownup.pinResetConfirmed'), isNull);
    expect(await restarted.read(grownUpProvider.notifier).unlock('2468'), isTrue);
    expect(restarted.read(grownUpOpenProvider), isTrue);
  });

  test('OPS-9/P1: Solo restore barrier stays locked/reset-required when sync is unavailable, never offering a stale existing-PIN shortcut', () async {
    for (final withAdultPin in [true, false]) {
      final db = DearthDb(NativeDatabase.memory());
      addTearDown(db.close);
      await db.kvSet('grownup.pinResetRequired', '1');
      await db.kvSet('grownup.pinResetConfirmed', '1');
      final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
      await seed.upsert('profiles', 'p-mom', {
        'name': 'Mom',
        'role': ProfileRole.adult,
        if (withAdultPin) 'pin_hash': hashPin('2468', iterations: 1),
      });
      final clock = _FakeClock(now);
      final c = plainContainer(db, clock, overrides: [
        initialSessionProvider.overrideWithValue(soloSession()),
        syncClientProvider.overrideWithValue(null),
        builtInHubProvider.overrideWith((ref) async => null),
      ]);
      await c.read(grownUpProvider.notifier).ready;
      await _waitProfiles(c);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(c.read(grownUpProvider).policyLoaded, isTrue);
      expect(c.read(grownUpProvider).policyError, isFalse);
      expect(c.read(grownUpProvider).pinResetRequired, isTrue);
      expect(c.read(grownUpProvider).pinResetConfirmed, isTrue);
      expect(c.read(grownUpProvider).pinResetSyncPending, isTrue, reason: 'unverified barrier stays pending/retry, adult PIN=$withAdultPin');
      expect(c.read(grownUpProvider.notifier).isOpen, isFalse);
      expect(c.read(grownUpOpenProvider), isFalse);
      expect(c.read(grownUpUnlockedProvider), isFalse);
      expect(c.read(grownUpActorProvider), isNull);
      expect(await c.read(grownUpProvider.notifier).recoverPinResetWithExistingPin('2468'), isFalse, reason: 'no stale existing-PIN shortcut while sync is unavailable');
      expect(await c.read(grownUpProvider.notifier).setNewPinAfterRestore('1357'), isFalse, reason: 'cannot write a PIN on an unverified replica');
      expect(await db.kvGet('grownup.pinResetRequired'), '1');
      final mom = await (db.select(db.profiles)..where((p) => p.id.equals('p-mom'))).getSingle();
      if (withAdultPin) {
        expect(verifyPin('2468', mom.pinHash!), isTrue);
        expect(verifyPin('1357', mom.pinHash!), isFalse);
      } else {
        expect(mom.pinHash, isNull);
      }
    }
  });

  test('OPS-9/P3: profile read failure in Solo restore policy sets policyError with retry and unlock does not throw', () async {
    final probe = _KvProbe();
    final db = DearthDb(NativeDatabase.memory().interceptWith(probe));
    addTearDown(db.close);
    await db.kvSet('grownup.pinResetRequired', '1');
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult});
    final clock = _FakeClock(now);
    var armed = true;
    final client = _RefreshingSyncClient(db, onRefresh: () {
      if (armed) {
        armed = false;
        probe.failProfiles = true;
      }
    });
    addTearDown(client.api.close);
    final c = plainContainer(db, clock, overrides: [
      initialSessionProvider.overrideWithValue(soloSession()),
      syncClientProvider.overrideWithValue(client),
    ]);
    await c.read(grownUpProvider.notifier).ready;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(probe.failProfiles, isTrue);
    expect(c.read(grownUpProvider).policyLoaded, isTrue);
    expect(c.read(grownUpProvider).policyError, isTrue);
    expect(c.read(grownUpProvider).pinResetRequired, isTrue);
    expect(c.read(grownUpProvider.notifier).isOpen, isFalse);
    expect(c.read(grownUpOpenProvider), isFalse);
    expect(c.read(grownUpUnlockedProvider), isFalse);
    expect(c.read(grownUpActorProvider), isNull);
    expect(await c.read(grownUpProvider.notifier).unlock('2468'), isFalse, reason: 'unlock catches so callers get false, never a thrown error');
    expect(await c.read(grownUpProvider.notifier).setNewPinAfterRestore('1357'), isFalse);

    probe.failProfiles = false;
    await c.read(grownUpProvider.notifier).retryPolicy();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c.read(grownUpProvider).policyError, isFalse);
    expect(c.read(grownUpProvider).pinResetRequired, isTrue);
    expect(c.read(grownUpProvider).pinResetConfirmed, isTrue);
    expect(await db.kvGet('grownup.pinResetConfirmed'), '1');
  });
}
