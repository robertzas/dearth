import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_hub/src/jobs/google_outbox.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Finding 3: one malformed op_log row must not crash catch-up / calendar
/// outbox or wedge devices in a reconnect loop.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late int now;
  late DearthDb db;
  late HubKernel kernel;

  setUp(() {
    now = DateTime.utc(2026, 12, 27, 12).millisecondsSinceEpoch;
    db = DearthDb(NativeDatabase.memory());
    kernel = HubKernel(db, wallClock: () => now);
  });
  tearDown(() => db.close());

  Future<int> badRow(String json, {String table = 'notes'}) async {
    await db.customStatement(
      'INSERT INTO op_log (op_id, tbl, row_id, op_json, device_id, received_ms) VALUES (?, ?, ?, ?, ?, ?)',
      [newId(), table, 'bad', json, 'dev', now],
    );
    return kernel.maxSeq();
  }

  test('finding 3: opsSince skips malformed op_log rows between good rows and keeps order', () async {
    await kernel.upsert('notes', 'n1', {'body': 'one'});
    final badJson = await badRow('{not json');
    await badRow('[]');
    await badRow(jsonEncode({'op': 'bad-kind', 't': 'notes', 'id': 'x', 'k': '?', 'f': <String, Object?>{}, 'h': 'h1'}));
    final badKind = await kernel.maxSeq();
    await kernel.upsert('notes', 'n2', {'body': 'two'});
    final last = await kernel.maxSeq();
    expect(badKind, greaterThan(badJson));

    final page = await kernel.opsSince(0, role: DeviceRole.kitchen, limit: 100);
    expect([for (final s in page) s.op.rowId], ['n1', 'n2']);
    expect(page.map((s) => s.seq), [1, last]);
    expect(page.map((s) => s.op.fields['body']), ['one', 'two']);
    expect(page.skipped, 3, reason: 'opsSince reports malformed op_log rows it skipped');
    expect(await kernel.pageEnd(0), last, reason: 'pageEnd advances the cursor past skipped rows');

    final afterBad = await kernel.opsSince(badJson, role: DeviceRole.kitchen, limit: 100);
    expect([for (final s in afterBad) s.op.rowId], ['n2']);
    expect(afterBad.skipped, 2);

    // OpsMsg carries the Hub-reported skipped count on the wire (default 0).
    final encoded = const OpsMsg(ops: [], upTo: 3, skipped: 2).encode();
    expect(SyncMessage.decode(encoded), isA<OpsMsg>().having((m) => m.skipped, 'skipped', 2));
    final legacy = SyncMessage.decode('{"type":"ops","ops":[],"upTo":0}') as OpsMsg;
    expect(legacy.skipped, 0);
  });

  test('finding 3: GoogleOutbox.collect skips a malformed events row and still advances its cursor', () async {
    final db = openHubDatabase(path: '', inMemory: true);
    addTearDown(db.close);
    final k = HubKernel(db, wallClock: () => now);
    final outbox = GoogleOutbox(k, JobStore(db));
    await k.upsert('events', 'e1', {'title': 'One', 'source_id': 'cal-family'});
    await db.customStatement(
      'INSERT INTO op_log (op_id, tbl, row_id, op_json, device_id, received_ms) VALUES (?, ?, ?, ?, ?, ?)',
      ['bad-event', 'events', 'broken', '{not json', 'dev', now],
    );
    await k.upsert('events', 'e2', {'title': 'Two', 'source_id': 'cal-family'});
    final last = await k.maxSeq();

    await outbox.collect();
    expect(outbox.waiting.keys, unorderedEquals(['e1', 'e2']));
    await outbox.save();
    final saved = await JobStore(db).data(GoogleOutbox.stateId);
    expect(saved['cursor'], last);
  });

  test('finding 3: a real WebSocket device catches up past a malformed op_log row and reaches live', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-ops-since-bad-');
    final hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', adminPassword: 'test-admin', jobsEnabled: false),
      inMemory: true,
    );
    try {
      await hub.context.kernel.upsert('households', Ids.household, {'name': 'Home'});
      final code = await hub.context.auth.enroll(name: 'Kitchen');
      final claimed = await hub.context.auth.claim(code, platform: 'test');
      final token = claimed.token!;
      await hub.context.kernel.upsert('notes', 'before', {'body': 'before'});
      final since = await hub.context.kernel.maxSeq();
      await hub.db.customStatement(
        'INSERT INTO op_log (op_id, tbl, row_id, op_json, device_id, received_ms) VALUES (?, ?, ?, ?, ?, ?)',
        ['bad-oplog-row', 'notes', 'broken', '{not json', 'dev', now],
      );
      await hub.context.kernel.upsert('notes', 'after', {'body': 'after'});
      final expectedEnd = await hub.context.kernel.maxSeq();
      final ws = WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:${hub.port}/api/sync'));
      addTearDown(() async {
        try {
          await ws.sink.close();
        } on Object {
          // already closed
        }
      });
      final messages = <SyncMessage>[];
      final live = Completer<void>();
      final welcomeCompleter = Completer<WelcomeMsg>();
      final errors = <Object>[];
      ws.stream.listen(
        (f) {
          final m = SyncMessage.decode(f as String);
          messages.add(m);
          if (m is WelcomeMsg && !welcomeCompleter.isCompleted) welcomeCompleter.complete(m);
          if (m is OpsMsg && m.live && !live.isCompleted) live.complete();
        },
        onError: errors.add,
      );
      ws.sink.add(HelloMsg(token: token, since: since, role: DeviceRole.kitchen, admin: false).encode());
      final welcome = await welcomeCompleter.future.timeout(const Duration(seconds: 5));
      expect(welcome.snapshotRequired, isFalse);
      await live.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(errors, isEmpty);
      expect(ws.closeCode, isNull, reason: 'the session stays open instead of wedging catch-up');
      final ops = [for (final m in messages) if (m is OpsMsg) ...m.ops];
      expect([for (final o in ops) o.op.rowId], ['after']);
      final finalOps = messages.whereType<OpsMsg>().last;
      expect(finalOps.upTo, expectedEnd);
      final skipped = messages.whereType<OpsMsg>().fold<int>(0, (n, m) => n + m.skipped);
      expect(skipped, 1, reason: 'the catch-up frame reports the malformed op_log row it skipped');
    } finally {
      await hub.stop();
      await dir.delete(recursive: true);
    }
  });

  test('finding 3: restoreBackup rejects a backup with a malformed op_log row', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-restore-malformed-');
    addTearDown(() => dir.delete(recursive: true));
    HubConfig config(String name) => HubConfig(
          dataDir: '${dir.path}/$name',
          secretKey: 'a' * 64,
          port: 0,
          host: '127.0.0.1',
          adminPassword: 'test-admin',
          fakeProviders: true,
          jobsEnabled: false,
          useVips: false,
        );
    final source = await DearthHub.start(config('source'), listen: false);
    await source.context.kernel.upsert('notes', 'n1', {'body': 'from backup'});
    final backup = await source.context.backups.manual();
    await source.stop();

    final bad = backup.copySync('${dir.path}/bad.db');
    raw.sqlite3.open(bad.path)
      ..execute("UPDATE op_log SET op_json = '{not json' WHERE seq = (SELECT MIN(seq) FROM op_log)")
      ..close();
    final target = config('target');
    await expectLater(
      restoreBackup(target, bad.path, blobsDir: '${dir.path}/source/blobs'),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('malformed op_log'))),
    );
    expect(File(target.dbPath).existsSync(), isFalse);
  });
}
