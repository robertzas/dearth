import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/core/sync/sync_client.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// The device sync client against a real in-process Hub (SPEC §8.4, §16.1).
void main() {
  // Each simulated device has its own in-memory database on purpose.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late DearthHub hub;
  final cleanups = <Future<void> Function()>[];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-sync-');
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, autoApprove: true, jobsEnabled: false),
      inMemory: true,
    );
  });

  tearDown(() async {
    for (final c in cleanups.reversed) {
      await c();
    }
    cleanups.clear();
    await hub.stop();
    await dir.delete(recursive: true);
  });

  Future<void> eventually(FutureOr<bool> Function() check, {String? reason}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!await check()) {
      if (DateTime.now().isAfter(deadline)) fail('Timed out waiting${reason == null ? '' : ' for $reason'}');
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  Future<_Device> device(String name, {_FlakyApi? flaky, int Function()? wallClock}) async {
    final api = flaky ?? HubApi(hub.url);
    final ticket = await api.startPairing(name: name, platform: 'test');
    final paired = await api.pairingStatus(ticket);
    expect(paired.approved, isTrue);
    api.token = paired.token;
    final d = _Device(name, api, paired.token!, wallClock: wallClock);
    cleanups.add(d.dispose);
    d.client.start();
    await eventually(() => d.client.state.phase == SyncPhase.live, reason: '$name to go live');
    return d;
  }

  test('§8.4.6 a new device bootstraps the household from a snapshot', () async {
    final a = await device('a');
    final household = await a.store.readRow('households', Ids.household);
    expect(household, isNotNull);
    expect(int.parse((await a.db.kvGet(SyncClient.cursorKey))!), greaterThan(0));
  });

  test('§8.4.3 a write on one device reaches another live', () async {
    final a = await device('a');
    final b = await device('b');
    await a.write('list_items', 'milk', {'list_id': Ids.shoppingList, 'text': 'Milk'});
    await eventually(() async => (await b.store.readRow('list_items', 'milk'))?['text'] == 'Milk', reason: 'fan-out');
    await eventually(() async => (await a.db.select(a.db.outbox).get()).isEmpty, reason: 'ack to clear the outbox');
  });

  test('§8.4.3 offline writes queue durably and flush on reconnect', () async {
    final a = await device('a');
    final b = await device('b');
    await a.client.stop();
    await a.write('list_items', 'eggs', {'list_id': Ids.shoppingList, 'text': 'Eggs'});
    expect(await a.db.select(a.db.outbox).get(), hasLength(1));
    a.client.start();
    await eventually(() async => (await b.store.readRow('list_items', 'eggs')) != null, reason: 'queued op to arrive');
  });

  test('§8.4.2 concurrent edits converge field by field', () async {
    final a = await device('a');
    final b = await device('b');
    await a.write('list_items', 'x', {'list_id': Ids.shoppingList, 'text': 'Bread', 'qty': 1});
    await eventually(() async => (await b.store.readRow('list_items', 'x')) != null);
    await a.write('list_items', 'x', {'text': 'Sourdough bread'});
    await b.write('list_items', 'x', {'qty': 2});
    Future<bool> converged() async {
      final ra = await a.store.readRow('list_items', 'x');
      final rb = await b.store.readRow('list_items', 'x');
      return ra?['text'] == 'Sourdough bread' && rb?['text'] == 'Sourdough bread' && ra?['qty'] == 2 && rb?['qty'] == 2;
    }

    await eventually(converged, reason: 'both fields on both devices');
  });

  test('§8.4.3 a rejected op is rolled back by a repair', () async {
    final a = await device('a');
    final hubRow = await a.store.readRow('households', Ids.household);
    final rejections = <Rejection>[];
    a.rejected = rejections.add;
    // Devices may not write Hub-only tables (weather is integration-owned).
    await a.write('weather_reports', Ids.weather, {'data': jsonEncode({'bogus': true})});
    await eventually(() => rejections.isNotEmpty, reason: 'the rejection');
    expect(rejections.single.reason, 'hub_only');
    await eventually(() async => (await a.store.readRow('weather_reports', Ids.weather)) == null, reason: 'the repair to drop the bogus row');
    expect((await a.store.readRow('households', Ids.household))?['name'], hubRow?['name']);
  });

  test('§8.4.1 a clock that ran a year ahead is taken back once the Hub rejects its stamps (BUG-9)', () async {
    var ahead = const Duration(days: 365).inMilliseconds;
    final a = await device('a', wallClock: () => DateTime.now().millisecondsSinceEpoch + ahead);
    Rejection? rejection;
    a.rejected = (r) {
      rejection = r;
      ahead = 0; // the clock is right again by the time of the repair
    };
    await a.write('notes', 'n1', {'body': 'from next year'});
    await eventually(() => rejection != null, reason: 'the rejection');
    expect(rejection!.reason, startsWith('clock_drift'));
    await eventually(() async => await a.store.readRow('notes', 'n1') == null, reason: 'the repair');
    rejection = null;
    await eventually(() => a.client.state.phase == SyncPhase.live, reason: 'live again');
    await a.write('notes', 'n2', {'body': 'from today'});
    await eventually(() async => await SyncStore(hub.db).readRow('notes', 'n2') != null, reason: 'the edit on the Hub');
    expect(rejection, isNull);
  });

  test('§8.4.6 a first snapshot that fails is asked for again, and nothing is skipped (BUG-1)', () async {
    final b = await device('b');
    await b.write('list_items', 'before', {'list_id': Ids.shoppingList, 'text': 'Milk'});
    await eventually(() async => (await b.db.select(b.db.outbox).get()).isEmpty);
    final api = _FlakyApi(hub.url);
    api.onFail = () async {
      // A live change while the download fails: it must not move the cursor.
      await b.write('list_items', 'during', {'list_id': Ids.shoppingList, 'text': 'Eggs'});
      await eventually(() async => (await b.db.select(b.db.outbox).get()).isEmpty);
    };
    api.failures = 1;
    final a = await device('a', flaky: api);
    expect(api.failures, 0);
    expect(await a.store.readRow('households', Ids.household), isNotNull);
    expect((await a.store.readRow('list_items', 'before'))?['text'], 'Milk');
    expect((await a.store.readRow('list_items', 'during'))?['text'], 'Eggs');
    await b.write('list_items', 'after', {'list_id': Ids.shoppingList, 'text': 'Bread'});
    await eventually(() async => (await a.store.readRow('list_items', 'after')) != null, reason: 'live changes after the retry');
  });

  test('§8.4.3 a repair whose snapshot fails still repairs (BUG-1)', () async {
    final api = _FlakyApi(hub.url);
    final a = await device('a', flaky: api);
    api.failures = 1;
    await a.write('weather_reports', Ids.weather, {'data': jsonEncode({'bogus': true})});
    await eventually(() => api.failures == 0, reason: 'the repair to fail once');
    expect(await a.store.readRow('weather_reports', Ids.weather), isNotNull);
    expect(await a.db.kvGet(SyncClient.cursorKey), '0', reason: 'a restart now must repair too');
    await eventually(() async => (await a.store.readRow('weather_reports', Ids.weather)) == null, reason: 'the second try to drop the bogus row');
    await eventually(() async => a.client.state.phase == SyncPhase.live && int.parse((await a.db.kvGet(SyncClient.cursorKey))!) > 0, reason: 'going on from the snapshot');
  });

  test('§8.4.6 a device with a cursor but no household starts again from a snapshot (BUG-1)', () async {
    final a = await device('a');
    await a.client.stop();
    await (a.db.delete(a.db.households)).go();
    expect(int.parse((await a.db.kvGet(SyncClient.cursorKey))!), greaterThan(0));
    a.client.start();
    await eventually(() async => (await a.store.readRow('households', Ids.household)) != null, reason: 'the snapshot');
  });

  test('§9.2 revoking a device disconnects it at once', () async {
    final a = await device('a');
    await hub.context.auth.revoke(a.client.deviceId!);
    await hub.context.connections.disconnect(a.client.deviceId!);
    await eventually(() => a.client.state.phase == SyncPhase.unauthorized, reason: 'unauthorized state');
  });

  test('§9.2 a call the Hub refuses for a removed token tells the app; one with no token does not', () async {
    final pairing = HubApi(hub.url);
    cleanups.add(() async => pairing.close());
    final paired = await pairing.pairingStatus(await pairing.startPairing(name: 'browser', platform: 'test'));
    var told = 0;
    final api = HubApi(hub.url, token: paired.token, onUnauthorized: () => told++);
    final stranger = HubApi(hub.url, onUnauthorized: () => told++);
    cleanups.add(() async {
      api.close();
      stranger.close();
    });
    await hub.context.auth.revoke(paired.deviceId!);
    await expectLater(api.get('/api/admin/oauth/google/start'), throwsA(isA<HubApiException>().having((e) => e.status, 'status', 401)));
    expect(told, 1);
    await expectLater(stranger.get('/api/admin/oauth/google/start'), throwsA(isA<HubApiException>().having((e) => e.friendly, 'friendly', contains('admin password'))));
    expect(told, 1, reason: 'never paired: nothing to take back');
  });
}

/// A Hub whose next [failures] snapshot downloads break, after [onFail].
class _FlakyApi extends HubApi {
  _FlakyApi(super.base);
  int failures = 0;
  Future<void> Function()? onFail;

  @override
  Future<Map<String, Object?>> snapshot() async {
    if (failures == 0) return super.snapshot();
    await onFail?.call();
    failures--;
    throw HubApiException(0, 'network');
  }
}

class _Device {
  _Device(this.name, this.api, String token, {int Function()? wallClock}) {
    db = DearthDb(NativeDatabase.memory());
    store = SyncStore(db);
    final clock = HlcClock(name, wallClock: wallClock);
    mutator = Mutator(
      store: store,
      clock: clock,
      sink: (ops) async {
        for (final op in ops) {
          await db.into(db.outbox).insert(OutboxCompanion.insert(opId: op.id, opJson: jsonEncode(op.toJson()), createdMs: 0));
        }
      },
    );
    client = SyncClient(
      db: db,
      store: store,
      clock: clock,
      api: api,
      token: token,
      appVersion: 'test',
      platform: 'test',
      onRejected: (r) => rejected?.call(r.single),
    );
  }

  final String name;
  final HubApi api;
  late final DearthDb db;
  late final SyncStore store;
  late final Mutator mutator;
  late final SyncClient client;
  void Function(Rejection r)? rejected;

  Future<void> write(String table, String id, Map<String, Object?> fields) async {
    await mutator.upsert(table, id, fields);
    client.kick();
  }

  Future<void> dispose() async {
    await client.dispose();
    api.close();
    await db.close();
  }
}
