import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/core/sync/sync_client.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// A minimal WebSocket/HTTP Hub for protocol-failure tests.
class _FakeHub {
  HttpServer? _server;
  final connections = <WebSocket>[];
  int snapshots = 0;
  Map<String, Object?> snapshot = {'seq': 0, 'schema': kSchemaMajor, 'tables': <String, Object?>{}};
  Future<void> Function(WebSocket ws, int index)? onSocket;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((req) async {
      if (req.uri.path == '/api/sync' && WebSocketTransformer.isUpgradeRequest(req)) {
        final ws = await WebSocketTransformer.upgrade(req);
        connections.add(ws);
        await onSocket?.call(ws, connections.length);
        return;
      }
      if (req.uri.path == '/api/sync/snapshot') {
        snapshots++;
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

class _Client {
  _Client._(this.hub, this.db, this.store, this.api, this.client);

  final _FakeHub hub;
  final DearthDb db;
  final SyncStore store;
  final HubApi api;
  final SyncClient client;

  static Future<_Client> start(
    _FakeHub hub, {
    Future<Map<String, Object?>> Function(String command, Map<String, Object?> args)? onCommand,
    String? initialRole,
    bool? initialAdmin,
  }) async {
    final db = DearthDb(NativeDatabase.memory());
    final store = SyncStore(db);
    final api = HubApi(hub.base, token: 't');
    final clock = HlcClock('dtest');
    final client = SyncClient(
      db: db,
      store: store,
      clock: clock,
      api: api,
      token: 't',
      appVersion: 'test',
      platform: 'test',
      initialRole: initialRole,
      initialAdmin: initialAdmin,
      onCommand: onCommand,
      telemetry: () => const {},
    );
    return _Client._(hub, db, store, api, client);
  }

  Future<void> dispose() async {
    await client.dispose();
    api.close();
    await db.close();
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late _FakeHub hub;
  final cleanups = <Future<void> Function()>[];

  setUp(() async {
    hub = _FakeHub();
    await hub.start();
  });

  tearDown(() async {
    for (final c in cleanups.reversed) {
      await c();
    }
    cleanups.clear();
    await hub.close();
  });

  Future<void> eventually(FutureOr<bool> Function() check, {String? reason, Duration timeout = const Duration(seconds: 12)}) async {
    final deadline = DateTime.now().add(timeout);
    while (!await check()) {
      if (DateTime.now().isAfter(deadline)) fail('Timed out waiting${reason == null ? '' : ' for $reason'}');
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  String helloType(Object? data) {
    final j = jsonDecode(data as String) as Map<String, Object?>;
    return j['type'] as String? ?? '';
  }

  test('SEC-15: a frame before welcome is rejected, no command runs, and the client reconnects', () async {
    var commands = 0;
    final c = await _Client.start(hub, onCommand: (cmd, args) async {
      commands++;
      return const {};
    });
    cleanups.add(c.dispose);
    hub.onSocket = (ws, i) async {
      if (i == 1) {
        ws.listen((_) {});
        // Hostile frame before any Welcome.
        ws.add(const CommandMsg(id: 'c1', command: 'reload').encode());
        return;
      }
      ws.listen((data) {
        if (helloType(data) == 'hello') {
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 1, hubTimeMs: 0, snapshotRequired: false).encode());
          ws.add(const OpsMsg(ops: [], upTo: 1, live: true).encode());
        }
      });
    };
    c.client.start();
    await eventually(() => c.client.state.phase == SyncPhase.live, reason: 'reconnect after pre-welcome frame');
    expect(commands, 0, reason: 'the pre-welcome command never ran');
    expect(hub.connections.length, greaterThanOrEqualTo(2), reason: 'forced reconnect');
    expect(c.client.state.error, isNull);
    expect(c.client.state.retryInS, isNull);
  });

  test('SEC-11: a malformed/skipped OpsMsg sets cursor 0, reconnects and repairs from a snapshot', () async {
    final c = await _Client.start(hub);
    cleanups.add(c.dispose);
    final releaseWelcome = Completer<void>();
    hub.snapshot = {
      'seq': 7,
      'schema': kSchemaMajor,
      'tables': {
        'households': [
          {'id': Ids.household, 'name': 'Repaired'},
        ],
      },
    };
    hub.onSocket = (ws, i) async {
      if (i == 1) {
        ws.listen((data) {
          if (helloType(data) != 'hello') return;
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 1, hubTimeMs: 0, snapshotRequired: false).encode());
          // One good op and one malformed (unknown kind) op: the decoder
          // skips the bad one and reports skipped=1.
          ws.add(jsonEncode({
            'type': 'ops',
            'ops': [
              {'s': 1, 'o': {'op': 'bad-op', 't': 'notes', 'id': 'n1', 'k': '?', 'f': <String, Object?>{}, 'h': 'h1'}},
            ],
            'upTo': 1,
            'live': false,
          }));
        });
        return;
      }
      ws.listen((data) async {
        if (helloType(data) != 'hello') return;
        await releaseWelcome.future;
        ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 7, hubTimeMs: 0, snapshotRequired: true).encode());
      });
    };
    c.client.start();
    await eventually(
      () async => (await c.db.kvGet(SyncClient.cursorKey)) == '0' && hub.connections.length >= 2,
      reason: 'skipped op to reset the cursor and reconnect',
    );
    expect(hub.snapshots, 0, reason: 'snapshot waits behind the second welcome');
    releaseWelcome.complete();
    await eventually(() => c.client.state.phase == SyncPhase.live && hub.snapshots == 1, reason: 'snapshot repair');
    expect((await c.store.readRow('households', Ids.household))?['name'], 'Repaired');
    expect(await c.db.kvGet(SyncClient.cursorKey), '7');
    expect(c.client.state.error, isNull);
    expect(c.client.state.retryInS, isNull);
  });

  test('§8.4.6: cursor 0 restart with an empty op_log (snapshot seq 0) still bootstraps', () async {
    final c = await _Client.start(hub);
    cleanups.add(c.dispose);
    await c.db.kvSet(SyncClient.cursorKey, '0');
    hub.snapshot = {
      'seq': 0,
      'schema': kSchemaMajor,
      'tables': {
        'households': [
          {'id': Ids.household, 'name': 'Seeded without ops'},
        ],
      },
    };
    hub.onSocket = (ws, i) async {
      ws.listen((data) {
        if (helloType(data) == 'hello') {
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 0, hubTimeMs: 0, snapshotRequired: true).encode());
        }
      });
    };
    c.client.start();
    await eventually(() => c.client.state.phase == SyncPhase.live, reason: 'empty-log snapshot bootstrap');
    expect(hub.snapshots, 1);
    expect((await c.store.readRow('households', Ids.household))?['name'], 'Seeded without ops');
    expect(await c.db.kvGet(SyncClient.cursorKey), '0');
  });

  test('§9.2/SEC-15: the client bootstraps when Welcome changes role even without snapshotRequired', () async {
    final c = await _Client.start(hub, initialRole: DeviceRole.kitchen, initialAdmin: false);
    cleanups.add(c.dispose);
    final hash = hashPin('2468', iterations: 1);
    hub.snapshot = {
      'seq': 3,
      'schema': kSchemaMajor,
      'tables': {
        'households': [
          {'id': Ids.household, 'name': 'The Parkers'},
        ],
        'lists': [
          {'id': 'l1', 'title': 'Groceries'},
        ],
        'profiles': [
          {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hash},
        ],
      },
    };
    final hellos = <Map<String, Object?>>[];
    hub.onSocket = (ws, i) async {
      ws.listen((data) {
        if (helloType(data) != 'hello') return;
        hellos.add(jsonDecode(data as String) as Map<String, Object?>);
        if (i == 1) {
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 3, hubTimeMs: 0, snapshotRequired: true).encode());
        } else {
          // An older Hub that only closes the socket with 4001 and sends the
          // new role with snapshotRequired false.
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kidRoom, admin: false, seq: 4, hubTimeMs: 0, snapshotRequired: false).encode());
        }
      });
    };
    c.client.start();
    await eventually(() => c.client.state.phase == SyncPhase.live && hub.snapshots == 1, reason: 'first kitchen snapshot');
    expect((await c.store.readRow('lists', 'l1'))?['title'], 'Groceries');
    expect((await c.store.readRow('profiles', 'p-mom'))?['pin_hash'], hash);
    expect(hellos.single['role'], DeviceRole.kitchen);
    expect(hellos.single['admin'], isFalse);

    hub.snapshot = {
      'seq': 4,
      'schema': kSchemaMajor,
      'tables': {
        'households': [
          {'id': Ids.household, 'name': 'The Parkers'},
        ],
        'profiles': [
          {'id': 'p-mom', 'name': 'Mom', 'role': ProfileRole.adult},
        ],
      },
    };
    await hub.connections.first.close();
    await eventually(() async => hub.snapshots >= 2 && c.client.state.phase == SyncPhase.live, reason: 'client-side role mismatch snapshot');
    expect(hellos, hasLength(2));
    expect(hellos.last['role'], DeviceRole.kitchen, reason: 'hello carries the replica identity, not the new Welcome role');
    expect(await c.store.readRow('lists', 'l1'), isNull);
    expect((await c.store.readRow('profiles', 'p-mom'))?['pin_hash'], isNull);
    expect(await c.db.kvGet(SyncClient.cursorKey), '4');
  });

  test('§8.4: nudge during teardown waits for the old socket and never schedules an extra reconnect', () async {
    final c = await _Client.start(hub);
    cleanups.add(c.dispose);
    final teardownReached = Completer<void>();
    final releaseTeardown = Completer<void>();
    c.client.debugBeforeTeardownClose = () async {
      if (!teardownReached.isCompleted) {
        teardownReached.complete();
        await releaseTeardown.future;
      }
    };
    var active = 0;
    final firstClosed = Completer<void>();
    hub.onSocket = (ws, i) async {
      active++;
      ws.listen(
        (data) {
          if (helloType(data) != 'hello') return;
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 1, hubTimeMs: 0, snapshotRequired: false).encode());
          ws.add(const OpsMsg(ops: [], upTo: 1, live: true).encode());
          if (i == 1) ws.add('{not-json');
        },
        onDone: () {
          active--;
          if (i == 1 && !firstClosed.isCompleted) firstClosed.complete();
        },
      );
    };
    c.client.start();
    await eventually(() => c.client.state.phase == SyncPhase.live, reason: 'first connection live');
    await teardownReached.future.timeout(const Duration(seconds: 5));
    expect(hub.connections, hasLength(1));
    expect(active, 1);

    c.client.nudge();
    // A racing connect would appear while teardown is still held here.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(hub.connections, hasLength(1), reason: 'nudge during teardown does not open an overlapping socket');
    expect(active, 1);

    releaseTeardown.complete();
    await eventually(() => c.client.state.phase == SyncPhase.live && hub.connections.length == 2 && active == 1,
        reason: 'one replacement connection after the old socket closed');
    await firstClosed.future.timeout(const Duration(seconds: 5));
    // Longer than the first reconnect backoff: a stale _onClosed timer or
    // duplicate connect would show up as a third connection.
    await Future<void>.delayed(const Duration(milliseconds: 2200));
    expect(hub.connections, hasLength(2), reason: 'no extra reconnect timer opened a third socket');
    expect(active, 1, reason: 'only the replacement socket remains active');
  });

  test('SEC-15: a malformed frame reconnects from the saved cursor', () async {
    final c = await _Client.start(hub);
    cleanups.add(c.dispose);
    hub.onSocket = (ws, i) async {
      ws.listen((data) {
        if (helloType(data) != 'hello') return;
        if (i == 1) {
          ws.add('{not-json');
          return;
        }
        ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 3, hubTimeMs: 0, snapshotRequired: false).encode());
        ws.add(const OpsMsg(ops: [], upTo: 3, live: true).encode());
      });
    };
    c.client.start();
    await eventually(() => c.client.state.phase == SyncPhase.live && hub.connections.length >= 2, reason: 'malformed-frame reconnect');
    expect(hub.snapshots, 0);
    expect(c.client.state.error, isNull);
    expect(c.client.state.retryInS, isNull);
  });
}
