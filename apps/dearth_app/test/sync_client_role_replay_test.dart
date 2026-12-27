import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/core/sync/sync_client.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// A minimal Hub that serves a fixed snapshot and records hellos/pushes
/// without acknowledging them, so pending outbox state is visible after
/// bootstrap.
class _ReplayHub {
  HttpServer? _server;
  final connections = <WebSocket>[];
  final hellos = <HelloMsg>[];
  final pushes = <List<Op>>[];
  final pushSeen = Completer<void>();
  late String role;
  late bool admin;
  late Map<String, Object?> snapshot;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((req) async {
      if (req.uri.path == '/api/sync' && WebSocketTransformer.isUpgradeRequest(req)) {
        final ws = await WebSocketTransformer.upgrade(req);
        connections.add(ws);
        ws.listen((data) {
          final m = SyncMessage.decode(data as String);
          if (m is HelloMsg) {
            hellos.add(m);
            ws.add(WelcomeMsg(deviceId: 'd1', role: role, admin: admin, seq: (snapshot['seq'] as num?)?.toInt() ?? 0, hubTimeMs: 0, snapshotRequired: true).encode());
          } else if (m is PushMsg) {
            pushes.add(m.ops);
            if (!pushSeen.isCompleted) pushSeen.complete();
          }
        });
        return;
      }
      if (req.uri.path == '/api/sync/snapshot') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(snapshot));
        await req.response.close();
        return;
      }
      req.response.statusCode = 404;
      await req.response.close();
    });
  }

  Uri get base => Uri.parse('http://127.0.0.1:${_server!.port}');

  Future<void> close() async {
    for (final ws in connections) {
      await ws.close();
    }
    await _server?.close(force: true);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late _ReplayHub hub;
  final cleanups = <Future<void> Function()>[];

  setUp(() async {
    hub = _ReplayHub();
    await hub.start();
  });

  tearDown(() async {
    for (final c in cleanups.reversed) {
      await c();
    }
    cleanups.clear();
    await hub.close();
  });

  Future<void> eventually(FutureOr<bool> Function() check, {String? reason}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!await check()) {
      if (DateTime.now().isAfter(deadline)) fail('Timed out waiting${reason == null ? '' : ' for $reason'}');
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  Future<void> seedLocal(DearthDb db, SyncStore store, HlcClock clock) async {
    await store.applyOpsBulk([
      Op(id: newId(), table: 'households', rowId: Ids.household, kind: OpKind.upsert, fields: {'name': 'Home'}, hlc: clock.tick().pack()),
    ]);
    await db.kvSet(SyncClient.cursorKey, '5');
    await db.kvSet(SyncClient.replicaRoleKey, DeviceRole.kitchen);
    await db.kvSet(SyncClient.replicaAdminKey, 'false');
  }

  Future<Mutator> mutatorFor(DearthDb db, SyncStore store, HlcClock clock) async {
    return Mutator(
      store: store,
      clock: clock,
      role: DeviceRole.kitchen,
      deviceId: 'd1',
      sink: (ops) async {
        await db.batch((b) => b.insertAll(db.outbox, [
              for (final op in ops) OutboxCompanion.insert(opId: op.id, opJson: jsonEncode(op.toJson()), createdMs: 0),
            ]));
      },
    );
  }

  SyncClient connectClient(DearthDb db, SyncStore store, HlcClock clock, HubApi api) {
    final client = SyncClient(
      db: db,
      store: store,
      clock: clock,
      api: api,
      token: 't',
      appVersion: 'test',
      platform: 'test',
      initialRole: DeviceRole.kitchen,
      initialAdmin: false,
    );
    cleanups.add(() async {
      await client.dispose();
      api.close();
    });
    return client;
  }

  test('P2/SEC-15: demotion bootstrap drops hidden-table and PIN-hash pending ops while replaying kid-valid intent', () async {
    hub
      ..role = DeviceRole.kidRoom
      ..admin = false
      ..snapshot = {
        'seq': 5,
        'schema': kSchemaMajor,
        'tables': {
          'households': [
            {'id': Ids.household, 'name': 'Home'},
          ],
          'profiles': [
            {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'sort_key': 'a'},
          ],
          'chore_instances': <Object?>[],
        },
      };
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = SyncStore(db);
    final clock = HlcClock('dev');
    await seedLocal(db, store, clock);
    final mutator = await mutatorFor(db, store, clock);
    final pendingList = mutator.makeOp('lists', 'l2', {'title': 'Pending groceries'});
    await mutator.commit([pendingList]);
    final pendingHash = mutator.makeOp('profiles', 'p-mom', {'pin_hash': hashPin('9999', iterations: 1)});
    await mutator.commit([pendingHash]);
    final pendingChore = mutator.makeOp('chore_instances', 'ci1', {'status': ChoreStatus.done});
    await mutator.commit([pendingChore]);
    // Sanity: before reconnect the kitchen replica holds the pending intent.
    expect((await store.readRow('lists', 'l2'))?['title'], 'Pending groceries');
    expect((await store.readRow('profiles', 'p-mom'))?['pin_hash'], isNotNull);

    final api = HubApi(hub.base, token: 't');
    final client = connectClient(db, store, clock, api);
    client.start();
    await eventually(() => client.state.phase == SyncPhase.live, reason: 'demoted bootstrap');
    await hub.pushSeen.future.timeout(const Duration(seconds: 5));

    expect(hub.hellos.single.role, DeviceRole.kitchen, reason: 'hello reports the old replica identity');
    expect(await store.readRow('lists', 'l2'), isNull, reason: 'hidden table pending op was not replayed');
    expect((await store.readRow('profiles', 'p-mom'))?['pin_hash'], isNull, reason: 'hidden PIN hash was not replayed');
    expect((await store.readRow('chore_instances', 'ci1'))?['status'], ChoreStatus.done, reason: 'kid-valid pending op replayed');
    final outbox = await db.select(db.outbox).get();
    expect(outbox.map((r) => r.opId), [pendingChore.id], reason: 'incompatible outbox rows are dropped; valid one stays until ack');
    expect(hub.pushes.expand((ops) => ops).map((o) => o.id), [pendingChore.id], reason: 'only writable ops are pushed');
  });

  test('P2: same-role bootstrap still replays normal pending outbox ops', () async {
    hub
      ..role = DeviceRole.kitchen
      ..admin = false
      ..snapshot = {
        'seq': 5,
        'schema': kSchemaMajor,
        'tables': {
          'households': [
            {'id': Ids.household, 'name': 'Home'},
          ],
          'notes': <Object?>[],
        },
      };
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = SyncStore(db);
    final clock = HlcClock('dev');
    await seedLocal(db, store, clock);
    final mutator = await mutatorFor(db, store, clock);
    final pending = mutator.makeOp('notes', 'n1', {'body': 'local note'});
    await mutator.commit([pending]);

    final api = HubApi(hub.base, token: 't');
    final client = connectClient(db, store, clock, api);
    client.start();
    await eventually(() => client.state.phase == SyncPhase.live, reason: 'same-role bootstrap');
    await hub.pushSeen.future.timeout(const Duration(seconds: 5));

    expect((await store.readRow('notes', 'n1'))?['body'], 'local note', reason: 'pending op replayed over snapshot');
    expect((await db.select(db.outbox).get()).map((r) => r.opId), [pending.id]);
    expect(hub.pushes.expand((ops) => ops).map((o) => o.id), [pending.id]);
  });
}
