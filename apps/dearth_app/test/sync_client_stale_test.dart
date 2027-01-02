import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/core/sync/sync_client.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _HoldHub {
  HttpServer? _server;
  final connections = <WebSocket>[];
  int snapshots = 0;
  Map<String, Object?> snapshot = {'seq': 0, 'schema': kSchemaMajor, 'tables': <String, Object?>{}};
  Completer<void>? snapshotGate;
  final snapshotRequested = Completer<void>();
  Future<void> Function(WebSocket ws, int index)? onSocket;
  Future<void> Function(HttpRequest req)? onSyncRequest;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((req) async {
      if (req.uri.path == '/api/sync' && WebSocketTransformer.isUpgradeRequest(req)) {
        await onSyncRequest?.call(req);
        try {
          final ws = await WebSocketTransformer.upgrade(req);
          connections.add(ws);
          await onSocket?.call(ws, connections.length);
        } on Object {
          // The client gave up before the handshake completed.
        }
        return;
      }
      if (req.uri.path == '/api/sync/snapshot') {
        snapshots++;
        if (!snapshotRequested.isCompleted) snapshotRequested.complete();
        final gate = snapshotGate;
        if (gate != null) await gate.future;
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

class _ReducedStore extends SyncStore {
  _ReducedStore(super.db);
  Completer<void>? applyGate;
  Completer<void>? applyEntered;

  @override
  Future<int> applyOpsBulk(List<Op> ops, {int Function(Op op)? seqOf}) async {
    final gate = applyGate;
    if (gate != null && ops.isNotEmpty) {
      applyEntered?.complete();
      await gate.future;
    }
    return super.applyOpsBulk(ops, seqOf: seqOf);
  }
}

/// Holds the outbox DELETE inside `_onAck` so a stop/dispose can happen while
/// the ACK transaction is in flight.
class _HoldAckDelete extends QueryInterceptor {
  bool armed = false;
  final entered = Completer<void>();
  final gate = Completer<void>();

  @override
  Future<int> runDelete(QueryExecutor executor, String statement, List<Object?> args) async {
    if (armed && statement.contains('outbox')) {
      armed = false;
      if (!entered.isCompleted) entered.complete();
      await gate.future;
    }
    return super.runDelete(executor, statement, args);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late _HoldHub hub;
  final cleanups = <Future<void> Function()>[];

  setUp(() async {
    hub = _HoldHub();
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
    final deadline = DateTime.now().add(const Duration(seconds: 12));
    while (!await check()) {
      if (DateTime.now().isAfter(deadline)) fail('Timed out waiting${reason == null ? '' : ' for $reason'}');
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  test('SEC-9/P2: a snapshot that resolves after dispose does not replace the database or cursor', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = SyncStore(db);
    final clock = HlcClock('dtest');
    await store.applyOpsBulk([
      Op(id: newId(), table: 'households', rowId: Ids.household, kind: OpKind.upsert, fields: {'name': 'Keep Home'}, hlc: clock.tick().pack()),
      Op(id: newId(), table: 'notes', rowId: 'sentinel', kind: OpKind.upsert, fields: {'body': 'keep'}, hlc: clock.tick().pack()),
    ]);
    await db.kvSet(SyncClient.cursorKey, '9');

    final gate = Completer<void>();
    hub.snapshotGate = gate;
    hub.snapshot = {
      'seq': 1,
      'schema': kSchemaMajor,
      'tables': {
        'households': [
          {'id': Ids.household, 'name': 'From the old Hub'},
        ],
      },
    };
    hub.onSocket = (ws, i) async {
      ws.listen((data) {
        final j = jsonDecode(data as String) as Map<String, Object?>;
        if (j['type'] == 'hello') {
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 1, hubTimeMs: 0, snapshotRequired: true).encode());
        }
      });
    };

    final api = HubApi(hub.base, token: 't');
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
    client.start();
    await hub.snapshotRequested.future.timeout(const Duration(seconds: 5));
    await client.dispose();
    gate.complete();
    await eventually(() => hub.snapshots == 1, reason: 'the delayed snapshot response to finish');
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect((await store.readRow('households', Ids.household))?['name'], 'Keep Home', reason: 'old snapshot must not replace the replica');
    expect((await store.readRow('notes', 'sentinel'))?['body'], 'keep');
    expect(await db.kvGet(SyncClient.cursorKey), '9', reason: 'old snapshot must not write the cursor');
  });

  test('SEC-9/P2: an ops batch delayed inside its transaction is rolled back after dispose', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = _ReducedStore(db);
    final clock = HlcClock('dtest');
    final gate = Completer<void>();
    final entered = Completer<void>();
    store.applyGate = gate;
    store.applyEntered = entered;
    hub.onSocket = (ws, i) async {
      ws.listen((data) {
        final j = jsonDecode(data as String) as Map<String, Object?>;
        if (j['type'] != 'hello') return;
        ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 1, hubTimeMs: 0, snapshotRequired: false).encode());
        ws.add(OpsMsg(ops: [
          SeqOp(1, Op(id: newId(), table: 'notes', rowId: 'n1', kind: OpKind.upsert, fields: {'body': 'late'}, hlc: clock.tick().pack())),
        ], upTo: 1, live: true).encode());
      });
    };
    final api = HubApi(hub.base, token: 't');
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
    client.start();
    await entered.future.timeout(const Duration(seconds: 5));
    await client.dispose();
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(await store.readRow('notes', 'n1'), isNull, reason: 'stale ops transaction was rolled back');
    expect(await db.kvGet(SyncClient.cursorKey), isNull, reason: 'stale cursor was not written');
    expect(client.state.phase, SyncPhase.idle);
  });

  test('SEC-9/P2: a delayed ack from an old session cannot delete outbox rows or reset the cursor after dispose', () async {
    final hold = _HoldAckDelete()..armed = true;
    final db = DearthDb(NativeDatabase.memory().interceptWith(hold));
    addTearDown(db.close);
    final store = SyncStore(db);
    final clock = HlcClock('dtest');
    await store.applyOpsBulk([
      Op(id: newId(), table: 'households', rowId: Ids.household, kind: OpKind.upsert, fields: {'name': 'Keep Home'}, hlc: clock.tick().pack()),
    ]);
    await db.kvSet(SyncClient.cursorKey, '9');
    await db.kvSet(SyncClient.replicaRoleKey, DeviceRole.kitchen);
    await db.kvSet(SyncClient.replicaAdminKey, 'false');
    final pending = Op(id: newId(), table: 'notes', rowId: 'n1', kind: OpKind.upsert, fields: {'body': 'pending'}, hlc: clock.tick().pack());
    await db.batch((b) => b.insertAll(db.outbox, [
          OutboxCompanion.insert(opId: pending.id, opJson: jsonEncode(pending.toJson()), createdMs: 0),
        ]));

    final pushSeen = Completer<void>();
    hub.onSocket = (ws, i) async {
      ws.listen((data) {
        final j = jsonDecode(data as String) as Map<String, Object?>;
        if (j['type'] == 'hello') {
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 9, hubTimeMs: 0, snapshotRequired: false).encode());
        } else if (j['type'] == 'push') {
          if (!pushSeen.isCompleted) pushSeen.complete();
          ws.add(AckMsg(batch: j['batch'] as String, accepted: const [], rejected: [Rejection(pending.id, 'acl:role')]).encode());
        }
      });
    };

    final rejections = <Rejection>[];
    final api = HubApi(hub.base, token: 't');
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
      onRejected: rejections.addAll,
    );
    cleanups.add(() async {
      await client.dispose();
      api.close();
    });
    client.start();
    await pushSeen.future.timeout(const Duration(seconds: 5));
    await hold.entered.future.timeout(const Duration(seconds: 5));

    // Stop the old session while its ACK transaction is stuck on the DELETE.
    await client.dispose();
    hold.gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(await db.select(db.outbox).get(), hasLength(1), reason: 'stale ack delete was rolled back');
    expect(await db.kvGet(SyncClient.cursorKey), '9', reason: 'stale ack did not reset the cursor for repair');
    expect(rejections, isEmpty, reason: 'stale ack did not surface a rejection on the stopped session');
    expect(client.state.phase, SyncPhase.idle);
  });

  test('finding 13/PR #24: start() after stop() during a pending handshake still connects', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = SyncStore(db);
    final clock = HlcClock('dtest');
    final firstRequest = Completer<void>();
    final release = Completer<void>();
    hub.onSyncRequest = (req) async {
      if (!firstRequest.isCompleted) {
        firstRequest.complete();
        await release.future;
      }
    };
    hub.onSocket = (ws, i) async {
      ws.listen((data) {
        final msg = SyncMessage.decode(data as String);
        if (msg is! HelloMsg) return;
        ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 0, hubTimeMs: 0, snapshotRequired: false).encode());
        ws.add(const OpsMsg(ops: [], upTo: 0, live: true).encode());
      });
    };
    final api = HubApi(hub.base, token: 't');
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
    client.start();
    await firstRequest.future.timeout(const Duration(seconds: 5));
    // Stop while ch.ready is still pending, then start again before it wakes.
    await client.stop();
    client.start();
    release.complete();
    await eventually(() => client.state.phase == SyncPhase.live, reason: 'restarted client to connect after stale handshake');
    expect(client.state.phase, SyncPhase.live);
  });
}
