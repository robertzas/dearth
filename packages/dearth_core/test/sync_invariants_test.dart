import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show Value, Variable, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Sync registry and migration invariants (ARCH-3).
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const localAndHubOnly = {
    'outbox',
    'kv_entries',
    'op_log',
    'device_auths',
    'pairings',
    'secrets',
    'blobs',
    'blob_origins',
    'recipe_cache',
    'job_states',
  };

  test('the sync table registry exactly partitions the database schema', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final tables = {for (final t in db.allTables) t.actualTableName};
    expect(kSyncTables.keys.toSet().intersection(localAndHubOnly), isEmpty, reason: 'disjoint sets');
    expect(tables, {...kSyncTables.keys, ...localAndHubOnly});
    final store = SyncStore(db);
    expect(store.syncedTables.toSet(), kSyncTables.keys.toSet());
    for (final spec in kSyncTables.values) {
      final columns = store.columnsOf(spec.name);
      expect(columns, containsAll(kSyncSystemColumns), reason: spec.name);
      for (final f in spec.hubFields) {
        expect(store.isDataColumn(spec.name, f), isTrue, reason: '${spec.name}.$f is a real data column');
        expect(deviceMayWriteField(spec, f), isFalse, reason: '${spec.name}.$f is hub-only');
      }
    }
    // Tables not in the registry must never expose sync columns.
    for (final t in db.allTables.where((t) => !kSyncTables.containsKey(t.actualTableName))) {
      final names = {for (final c in t.$columns) c.name};
      expect(names.intersection(kSyncSystemColumns.difference({'id'})), isEmpty, reason: t.actualTableName);
    }
  });

  test('ARCH-3/CI-11: a chained v1 database migrates to current, keeps its data and matches a fresh schema', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-chained-schema');
    addTearDown(() => dir.delete(recursive: true));
    final migratedPath = '${dir.path}/migrated.db';
    final freshPath = '${dir.path}/fresh.db';

    // Start from current and rewind to version 1 (dropping every later table,
    // column and index) to exercise all migration steps in one open.
    var db = DearthDb(NativeDatabase(File(migratedPath)));
    await db.into(db.households).insert(HouseholdsCompanion.insert(id: Ids.household, name: const Value('Chained family')));
    await db.into(db.events).insert(EventsCompanion.insert(
          id: 'google-ev',
          sourceId: const Value('cal-family'),
          remoteId: const Value('google-123'),
          title: const Value('Old event'),
        ));
    await db.into(db.blobs).insert(BlobsCompanion.insert(sha: 'a' * 64, mime: 'image/jpeg', bytes: 1, origin: const Value('https://example.test/x'), createdMs: 1));
    await db.into(db.notes).insert(NotesCompanion.insert(id: 'note-1', body: const Value('Keep me')));
    await db.customStatement('DROP TABLE recipe_cache');
    await db.customStatement('DROP TABLE blob_origins');
    await db.customStatement('DROP INDEX game_events_kid');
    await db.customStatement('DROP INDEX game_events_ladder');
    await db.customStatement('DROP INDEX op_log_tbl_seq');
    await db.customStatement('DROP INDEX op_log_received');
    await db.customStatement('ALTER TABLE events DROP COLUMN remote_source_id');
    await db.customStatement('ALTER TABLE blobs DROP COLUMN last_read_ms');
    await db.customStatement('PRAGMA user_version = 1');
    await db.close();

    db = DearthDb(NativeDatabase(File(migratedPath)));
    addTearDown(db.close);
    // Opening runs the migration chain; reading forces it.
    final house = await db.select(db.households).getSingle();
    expect(house.name, 'Chained family');
    expect((await db.select(db.notes).getSingle()).body, 'Keep me');
    final ev = await db.select(db.events).getSingle();
    expect((ev.title, ev.remoteSourceId), ('Old event', 'cal-family'));
    final blob = await db.select(db.blobs).getSingle();
    expect(blob.lastReadMs, isNotNull);
    expect(await db.select(db.recipeCache).get(), isEmpty);
    expect(await db.select(db.blobOrigins).get(), hasLength(1));
    for (final idx in ['game_events_kid', 'game_events_ladder', 'op_log_tbl_seq', 'op_log_received', 'blob_origins_sha']) {
      final found = await db.customSelect("SELECT 1 FROM sqlite_master WHERE type='index' AND name = ?", variables: [Variable<String>(idx)]).get();
      expect(found, isNotEmpty, reason: idx);
    }
    expect(await db.customSelect('PRAGMA user_version').map((r) => r.read<int>('user_version')).getSingle(), db.schemaVersion);

    final fresh = DearthDb(NativeDatabase(File(freshPath)));
    addTearDown(fresh.close);
    await fresh.select(fresh.households).get();
    expect(await _schema(db), await _schema(fresh));
  });
}

/// Tables, columns (with nullability, defaults and primary key), foreign keys,
/// indexes (uniqueness, origin, partial and SQL) and triggers. Column order
/// may differ because additive migrations append columns while a fresh create
/// puts them in place, so columns and indexes are sorted by name and index
/// columns by sequence.
Future<Map<String, Object>> _schema(DearthDb db) async {
  final tables = await db.customSelect("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name").get();
  final out = <String, Object>{};
  for (final t in tables.map((r) => r.read<String>('name'))) {
    final cols = await db.customSelect('PRAGMA table_info("$t")').get();
    final columns = [
      for (final c in cols)
        {
          'name': c.data['name'],
          'type': c.data['type'],
          'notnull': c.data['notnull'],
          'dflt_value': c.data['dflt_value'],
          'pk': c.data['pk'],
        }
    ]..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
    final fkRows = await db.customSelect('PRAGMA foreign_key_list("$t")').get();
    final foreignKeys = [
      for (final f in fkRows)
        {
          'id': f.data['id'],
          'seq': f.data['seq'],
          'table': f.data['table'],
          'from': f.data['from'],
          'to': f.data['to'],
          'on_update': f.data['on_update'],
          'on_delete': f.data['on_delete'],
          'match': f.data['match'],
        }
    ]..sort((a, b) => _rowKey(a).compareTo(_rowKey(b)));
    final indexRows = await db.customSelect('PRAGMA index_list("$t")').get();
    final indexes = <Map<String, Object?>>[];
    for (final i in indexRows) {
      final name = i.read<String>('name');
      final sql = await db.customSelect("SELECT sql FROM sqlite_master WHERE type='index' AND name = ?", variables: [Variable<String>(name)]).getSingleOrNull();
      final info = await db.customSelect('PRAGMA index_info("$name")').get();
      final ordered = [...info]..sort((a, b) => a.read<int>('seqno').compareTo(b.read<int>('seqno')));
      indexes.add({
        'name': name,
        'unique': i.data['unique'],
        'origin': i.data['origin'],
        'partial': i.data['partial'],
        'columns': [for (final c in ordered) c.data['name']],
        'sql': sql?.read<String?>('sql'),
      });
    }
    indexes.sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
    final triggerRows = await db.customSelect("SELECT name, sql FROM sqlite_master WHERE type='trigger' AND tbl_name = ? ORDER BY name", variables: [Variable<String>(t)]).get();
    out[t] = {
      'columns': columns,
      'foreign_keys': foreignKeys,
      'indexes': indexes,
      'triggers': [for (final r in triggerRows) {'name': r.data['name'], 'sql': r.data['sql']}],
    };
  }
  return out;
}

String _rowKey(Map<String, Object?> row) => row.entries.map((e) => '${e.key}=${e.value}').join('|');
