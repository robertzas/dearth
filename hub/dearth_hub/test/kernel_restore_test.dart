import 'dart:async';
import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Solo restore semantics (OPS-9, SPEC §8.7): restore keeps newer local edits
/// per field, replaces fresh Solo seed rows, verifies blobs; move still takes
/// over by stamping now.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late int now;

  HubKernel kernel() {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    return HubKernel(db, wallClock: () => now);
  }

  bool truthy(Object? v) => v == true || v == 1 || (v is num && v != 0);

  test('restore keeps newer local field edits and adds rows only in the backup; move takes over', () async {
    now = 1000;
    final source = kernel();
    await source.upsert('notes', 'n1', {'body': 'old', 'pinned': false});
    await source.upsert('notes', 'n2', {'body': 'only in backup'});
    final backup = await source.snapshot(DeviceRole.personal);
    final sourceN2Clock = decodeClock((await source.store.readRow('notes', 'n2'))!['sync_clock'] as String?);

    now = 2000;
    final target = kernel();
    await target.upsert('notes', 'n1', {'body': 'new local edit'});
    await target.upsert('notes', 'n3', {'body': 'local after backup'});
    await target.importSnapshot(backup, restore: true);

    final n1 = await target.store.readRow('notes', 'n1');
    expect(n1!['body'], 'new local edit', reason: 'newer local edit survives restore');
    expect(truthy(n1['pinned']), isFalse, reason: 'a field only in the backup is brought back');
    expect((await target.store.readRow('notes', 'n2'))!['body'], 'only in backup');
    expect((await target.store.readRow('notes', 'n3'))!['body'], 'local after backup');
    final targetN2Clock = decodeClock((await target.store.readRow('notes', 'n2'))!['sync_clock'] as String?);
    expect(targetN2Clock['body'], sourceN2Clock['body'], reason: 'exported HLC is preserved, not stamped now');

    // Move semantics stay take-over: stamping now lets the moving household
    // beat an older local edit on the destination.
    now = 2500;
    final moving = kernel();
    await moving.upsert('notes', 'n1', {'body': 'destination edit'});
    now = 4000;
    await moving.importSnapshot(backup);
    expect((await moving.store.readRow('notes', 'n1'))!['body'], 'old');
  });

  test('restore into a fresh Solo setup replaces boot/setup seed rows and removes the placeholder', () async {
    now = 1000;
    final source = kernel();
    await source.upsert('households', Ids.household, {'name': 'Backup Family', 'timezone': 'America/Denver'});
    await source.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult});
    await source.upsert('lists', Ids.shoppingList, {'title': 'Backup Shopping', 'kind': 'shopping'});
    await source.upsert('notes', 'n1', {'body': 'from backup'});
    final backup = await source.snapshot(DeviceRole.personal);

    now = 5000;
    final fresh = kernel();
    await fresh.upsert('households', Ids.household, {'name': 'Fresh Solo', 'timezone': 'UTC'});
    await fresh.upsert('lists', Ids.shoppingList, {'title': 'Fresh Shopping', 'kind': 'shopping'});
    await fresh.upsert('profiles', 'p-placeholder', {'name': 'Placeholder', 'role': ProfileRole.adult});
    final seeds = <Map<String, String>>[];
    for (final table in fresh.store.syncedTables) {
      if (table == 'devices') continue;
      for (final row in await fresh.store.readAll(table)) {
        final id = row['id'];
        final clock = row['sync_clock'];
        if (id is String && clock is String && clock.isNotEmpty && clock != '{}') {
          seeds.add({'table': table, 'id': id, 'clock': clock});
        }
      }
    }
    await fresh.db.kvSet('solo.seedRows', jsonEncode(seeds));

    await fresh.importSnapshot({...backup, 'restore': true});

    expect((await fresh.store.readRow('households', Ids.household))!['name'], 'Backup Family');
    expect((await fresh.store.readRow('households', Ids.household))!['timezone'], 'America/Denver');
    expect((await fresh.store.readRow('lists', Ids.shoppingList))!['title'], 'Backup Shopping');
    expect((await fresh.store.readRow('profiles', 'p-mom'))!['name'], 'Mom');
    final placeholder = await fresh.store.readRow('profiles', 'p-placeholder');
    expect(placeholder, isNotNull);
    expect(truthy(placeholder!['deleted']), isTrue, reason: 'untouched fresh Solo placeholder is removed');
    expect((await fresh.store.readRow('notes', 'n1'))!['body'], 'from backup');
  });

  test('an untouched fresh Solo seed the user edited after setup is kept on restore', () async {
    now = 1000;
    final source = kernel();
    await source.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult});
    final backup = await source.snapshot(DeviceRole.personal);

    now = 2000;
    final fresh = kernel();
    await fresh.upsert('profiles', 'p-placeholder', {'name': 'Placeholder', 'role': ProfileRole.adult});
    final seeds = <Map<String, String>>[];
    for (final table in fresh.store.syncedTables) {
      if (table == 'devices') continue;
      for (final row in await fresh.store.readAll(table)) {
        final id = row['id'];
        final clock = row['sync_clock'];
        if (id is String && clock is String && clock.isNotEmpty && clock != '{}') seeds.add({'table': table, 'id': id, 'clock': clock});
      }
    }
    await fresh.db.kvSet('solo.seedRows', jsonEncode(seeds));
    now = 2100;
    await fresh.upsert('profiles', 'p-placeholder', {'name': 'Renamed by user'});

    now = 3000;
    await fresh.importSnapshot(backup, restore: true);
    final p = await fresh.store.readRow('profiles', 'p-placeholder');
    expect(truthy(p!['deleted']), isFalse);
    expect(p['name'], 'Renamed by user');
  });

  test('an older backup tombstone does not hide a row edited after it', () async {
    now = 1000;
    final source = kernel();
    await source.upsert('notes', 'n1', {'body': 'to delete'});
    now = 1500;
    await source.delete('notes', 'n1');
    final backup = await source.snapshot(DeviceRole.personal);

    now = 3000;
    final target = kernel();
    await target.upsert('notes', 'n1', {'body': 'alive newer'});
    now = 4000;
    await target.importSnapshot(backup, restore: true);
    final row = await target.store.readRow('notes', 'n1');
    expect(truthy(row!['deleted']), isFalse);
    expect(row['body'], 'alive newer');
  });

  test('restore keeps local append-only rows and brings in backup entries', () async {
    now = 1000;
    final source = kernel();
    await source.write([source.mutator.makeOp('ledger_entries', 'l1', {'profile_id': 'p-ava', 'delta': 1, 'reason': 'chore'}, kind: OpKind.insertOnly)]);
    await source.write([source.mutator.makeOp('ledger_entries', 'l2', {'profile_id': 'p-ava', 'delta': 2, 'reason': 'chore'}, kind: OpKind.insertOnly)]);
    final backup = await source.snapshot(DeviceRole.personal);

    now = 2000;
    final target = kernel();
    await target.write([target.mutator.makeOp('ledger_entries', 'l1', {'profile_id': 'p-ava', 'delta': 99, 'reason': 'chore'}, kind: OpKind.insertOnly)]);
    now = 3000;
    await target.importSnapshot(backup, restore: true);
    expect((await target.store.readRow('ledger_entries', 'l1'))!['delta'], 99);
    expect((await target.store.readRow('ledger_entries', 'l2'))!['delta'], 2);
  });

  test('import refuses rows referencing blobs the Hub does not have, for restore and move', () async {
    final sha = 'a' * 64;
    now = 1000;
    final source = kernel();
    await source.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'avatar_blob': jsonEncode({'sha': sha, 'aspect': 1, 'crop': [0, 0, 1]})});
    final backup = await source.snapshot(DeviceRole.personal);

    final target = kernel();
    await expectLater(target.importSnapshot(backup, restore: true), throwsFormatException);
    await expectLater(target.importSnapshot(backup), throwsFormatException);
    await target.db.customStatement('INSERT INTO blobs (sha, mime, bytes, created_ms) VALUES (?, ?, ?, ?)', [sha, 'image/png', 4, 0]);
    await target.importSnapshot(backup, restore: true);
    expect((await target.store.readRow('profiles', 'p-mom'))!['name'], 'Mom');
  });

  test('import verifies referenced blob files when a file probe is supplied', () async {
    final sha = 'b' * 64;
    now = 1000;
    final source = kernel();
    await source.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'avatar_blob': jsonEncode({'sha': sha, 'aspect': 1})});
    final backup = await source.snapshot(DeviceRole.personal);

    final target = kernel();
    await target.db.customStatement('INSERT INTO blobs (sha, mime, bytes, created_ms) VALUES (?, ?, ?, ?)', [sha, 'image/png', 4, 0]);
    await expectLater(target.importSnapshot(backup, restore: true, blobFileExists: (_) => false), throwsFormatException);
    expect(await target.store.readRow('profiles', 'p-mom'), isNull, reason: 'a missing blob file refuses the whole import');
    await target.importSnapshot(backup, restore: true, blobFileExists: (_) => true);
    expect((await target.store.readRow('profiles', 'p-mom'))!['name'], 'Mom');
  });

  test('restore rejects far-future field/row clocks without writing rows or moving the clock', () async {
    now = DateTime.utc(2026, 12, 27, 12).millisecondsSinceEpoch;
    final source = kernel();
    await source.upsert('notes', 'n1', {'body': 'from backup', 'pinned': true});
    final backup = await source.snapshot(DeviceRole.personal);
    final future = now + const Duration(days: 365).inMilliseconds;
    final tables = (backup['tables']! as Map).cast<String, Object?>();

    Map<String, Object?> patchedCopy(Map<String, Object?> row, Map<String, Object?> changes) => {...row, ...changes};
    final originalNotes = (tables['notes']! as List).cast<Map<String, Object?>>();
    final badField = patchedCopy(originalNotes.single, {
      'sync_clock': jsonEncode({...decodeClock(originalNotes.single['sync_clock'] as String), 'body': Hlc(future, 0, 'hub').pack()}),
    });
    final badRow = patchedCopy(originalNotes.single, {'sync_hlc': Hlc(future, 0, 'hub').pack()});

    for (final row in [badField, badRow]) {
      final target = kernel();
      final heard = <SeqOp>[];
      target.addListener((ops, _) => heard.addAll(ops));
      final before = target.clock.last;
      final bad = {
        ...backup,
        'tables': {
          ...tables,
          'notes': [row],
        },
      };
      await expectLater(target.importSnapshot(bad, restore: true), throwsFormatException);
      expect(await target.store.readRow('notes', 'n1'), isNull, reason: 'no row is written for a future clock');
      expect(target.clock.last, before, reason: 'the Hub clock is not moved by a rejected backup');
      expect(heard, isEmpty, reason: 'listeners are not notified for a rejected import');
    }

    // A normal restore keeps its exported clocks (bounded by wall + drift).
    final ok = kernel();
    await ok.importSnapshot(backup, restore: true);
    final clock = decodeClock((await ok.store.readRow('notes', 'n1'))!['sync_clock'] as String?);
    expect(clock['body'], decodeClock(originalNotes.single['sync_clock'] as String)['body']);
  });

  test('a concurrent seed-row edit waits for the import transaction and survives', () async {
    now = 1000;
    final source = kernel();
    await source.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult});
    final backup = await source.snapshot(DeviceRole.personal);

    now = 5000;
    final pause = _PauseOnProfilesSelect();
    final freshDb = DearthDb(NativeDatabase.memory().interceptWith(pause));
    addTearDown(freshDb.close);
    final fresh = HubKernel(freshDb, wallClock: () => now);
    await fresh.upsert('profiles', 'p-placeholder', {'name': 'Placeholder', 'role': ProfileRole.adult});
    final seeds = <Map<String, String>>[];
    for (final table in fresh.store.syncedTables) {
      if (table == 'devices') continue;
      for (final row in await fresh.store.readAll(table)) {
        final id = row['id'];
        final clock = row['sync_clock'];
        if (id is String && clock is String && clock.isNotEmpty && clock != '{}') seeds.add({'table': table, 'id': id, 'clock': clock});
      }
    }
    await fresh.db.kvSet('solo.seedRows', jsonEncode(seeds));
    pause.enabled = true;

    final importFuture = fresh.importSnapshot(backup, restore: true);
    await pause.hit.future;
    now = 7000;
    final editOp = Op(
      id: newId(),
      table: 'profiles',
      rowId: 'p-placeholder',
      kind: OpKind.upsert,
      fields: const {'name': 'Edited by user', 'deleted': false},
      hlc: const Hlc(7000, 0, 'zz-device').pack(),
    );
    var editDone = false;
    final editFuture = fresh.accept(const DeviceIdentity(deviceId: 'd-edit', role: DeviceRole.kitchen, admin: true), [editOp]).then((r) {
      editDone = true;
      return r;
    });
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(editDone, isFalse, reason: 'a concurrent edit cannot commit inside the import transaction');

    pause.release.complete();
    await importFuture;
    final (accepted, rejected) = await editFuture;
    expect(rejected, isEmpty);
    expect(accepted, [editOp.id]);
    final row = await fresh.store.readRow('profiles', 'p-placeholder');
    expect(row, isNotNull);
    expect(truthy(row!['deleted']), isFalse, reason: 'the user edit survives after the restore');
    expect(row['name'], 'Edited by user');
    expect((await fresh.store.readRow('profiles', 'p-mom'))!['name'], 'Mom');
  });

  Map<String, Object?> stripProfilePins(Map<String, Object?> backup) {
    Map<String, Object?> withoutPinHash(Map<Object?, Object?> raw) {
      final row = <String, Object?>{};
      raw.forEach((k, v) {
        if (k is String && k != 'pin_hash') row[k] = v;
      });
      final clock = row['sync_clock'];
      if (clock is String && clock.contains('pin_hash')) {
        final decoded = (jsonDecode(clock) as Map).cast<String, Object?>()..remove('pin_hash');
        row['sync_clock'] = jsonEncode(decoded);
      }
      return row;
    }

    final out = Map<String, Object?>.from(backup);
    final tables = Map<Object?, Object?>.from(out['tables']! as Map);
    final profiles = tables['profiles'];
    if (profiles is List) {
      tables['profiles'] = [
        for (final raw in profiles)
          if (raw is Map) withoutPinHash(raw.cast<Object?, Object?>()) else raw,
      ];
    }
    out['tables'] = tables;
    return out;
  }

  test('OPS-9: restoring a stripped Solo backup over the same Hub clears the old PIN hash', () async {
    now = 1000;
    final hub = kernel();
    await hub.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)});
    // Same-Hub Solo also recorded the fresh setup rows as seeds.
    final seeds = <Map<String, String>>[];
    for (final table in hub.store.syncedTables) {
      if (table == 'devices') continue;
      for (final row in await hub.store.readAll(table)) {
        final id = row['id'];
        final clock = row['sync_clock'];
        if (id is String && clock is String && clock.isNotEmpty && clock != '{}') seeds.add({'table': table, 'id': id, 'clock': clock});
      }
    }
    await hub.db.kvSet('solo.seedRows', jsonEncode(seeds));

    final backup = stripProfilePins(await hub.snapshot(DeviceRole.personal));
    now = 2000;
    await hub.importSnapshot(backup, restore: true);

    final row = await hub.store.readRow('profiles', 'p-mom');
    expect(row!['pin_hash'], isNull, reason: 'the stripped PIN is an explicit clear on same-Hub restore');
    final adults = await hub.db.select(hub.db.profiles).get();
    expect(adults.where((p) => p.role == ProfileRole.adult && p.pinHash != null && p.pinHash!.trim().isNotEmpty), isEmpty,
        reason: 'setNewPinAfterRestore sees no existing adult PIN');
  });

  test('restore of a stripped backup keeps a PIN edited on this Hub after the backup', () async {
    now = 1000;
    final hub = kernel();
    await hub.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('1111', iterations: 1)});
    final backup = stripProfilePins(await hub.snapshot(DeviceRole.personal));
    final newerPin = hashPin('2222', iterations: 1);
    now = 2000;
    await hub.upsert('profiles', 'p-mom', {'pin_hash': newerPin});
    now = 3000;
    await hub.importSnapshot(backup, restore: true);
    expect((await hub.store.readRow('profiles', 'p-mom'))!['pin_hash'], newerPin, reason: 'newer local PIN edit wins per field');
  });

  test('fresh Solo restore of a stripped backup has no PIN; move does not clear a local PIN', () async {
    now = 1000;
    final source = kernel();
    await source.upsert('profiles', 'p-mom', {'name': 'Backup Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('1111', iterations: 1)});
    final backup = stripProfilePins(await source.snapshot(DeviceRole.personal));

    now = 2000;
    final fresh = kernel();
    await fresh.importSnapshot(backup, restore: true);
    final restored = await fresh.store.readRow('profiles', 'p-mom');
    expect(restored!['name'], 'Backup Mom');
    expect(restored['pin_hash'], isNull, reason: 'fresh restore inserts the profile without a PIN');

    final oldPin = hashPin('3333', iterations: 1);
    final moving = kernel();
    now = 3000;
    await moving.upsert('profiles', 'p-mom', {'name': 'Local Mom', 'role': ProfileRole.adult, 'pin_hash': oldPin});
    now = 4000;
    await moving.importSnapshot(backup); // move, not restore
    final moved = await moving.store.readRow('profiles', 'p-mom');
    expect(moved!['name'], 'Backup Mom');
    expect(moved['pin_hash'], oldPin, reason: 'move/import semantics are unchanged; only restore clears');
  });
  test('restoring an older weather report preserves the newer op_log row so offline catch-up reaches newer', () async {
    now = 1000;
    final source = kernel();
    await source.write([
      source.mutator.makeOp('weather_reports', Ids.weather, {'data': '{"temp":1}', 'fetched_ms': 1000}),
    ]);
    final backup = await source.snapshot(DeviceRole.personal);

    now = 2000;
    final target = kernel();
    await target.write([
      target.mutator.makeOp('weather_reports', Ids.weather, {'data': '{"temp":2}', 'fetched_ms': 2000}),
    ]);
    final newerSeq = await target.maxSeq();

    now = 3000;
    await target.importSnapshot(backup, restore: true);
    expect((await target.store.readRow('weather_reports', Ids.weather))!['fetched_ms'], 2000, reason: 'older restore loses LWW');

    final log = await target.opsSince(0, role: DeviceRole.kitchen);
    expect(log.map((s) => s.seq), contains(newerSeq), reason: 'the newer weather log row was not pruned by the older restore op');

    // An offline display replaying the log ends at the newer report.
    final device = DearthDb(NativeDatabase.memory());
    addTearDown(device.close);
    final deviceStore = SyncStore(device);
    await deviceStore.applyOpsBulk([for (final s in log) s.op]);
    expect((await deviceStore.readRow('weather_reports', Ids.weather))!['fetched_ms'], 2000);
  });
}

class _PauseOnProfilesSelect extends QueryInterceptor {
  final hit = Completer<void>();
  final release = Completer<void>();
  bool enabled = false;
  bool _paused = false;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    if (enabled && !_paused && statement.contains('FROM "profiles"')) {
      _paused = true;
      hit.complete();
      await release.future;
    }
    return super.runSelect(executor, statement, args);
  }
}
