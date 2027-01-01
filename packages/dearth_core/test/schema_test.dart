import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Schema migrations (SPEC §8.4.5): a database made by an older version
/// opens in this one with its data intact and the new tables added.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('version 1 → 2: the Hub gains its recipe cache; existing rows stay', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-schema');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/dearth.db');

    // A version 1 database: today's tables without the recipe cache.
    var db = DearthDb(NativeDatabase(file));
    await db.into(db.jobStates).insert(JobStatesCompanion.insert(id: 'photos'));
    await db.customStatement('DROP TABLE recipe_cache');
    await db.customStatement('PRAGMA user_version = 1');
    await db.close();

    db = DearthDb(NativeDatabase(file));
    addTearDown(db.close);
    expect(await db.select(db.recipeCache).get(), isEmpty, reason: 'the table exists');
    await db.into(db.recipeCache).insert(RecipeCacheCompanion.insert(id: 'themealdb:1', source: 'themealdb', title: 'Tacos', data: '{}', firstSeenMs: 1, lastSeenMs: 1));
    expect(await db.select(db.recipeCache).get(), hasLength(1));
    expect((await db.select(db.jobStates).get()).single.id, 'photos');
    expect(await db.customSelect('PRAGMA user_version').map((r) => r.read<int>('user_version')).getSingle(), db.schemaVersion);
  });

  test('version 2 → 3: game events gain their per-kid index; rows stay', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-schema');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/dearth.db');

    var db = DearthDb(NativeDatabase(file));
    await db.into(db.gameEvents).insert(GameEventsCompanion.insert(id: 'g1', profileId: const Value('ava'), game: const Value('dots')));
    await db.customStatement('DROP INDEX game_events_kid');
    await db.customStatement('PRAGMA user_version = 2');
    await db.close();

    db = DearthDb(NativeDatabase(file));
    addTearDown(db.close);
    final indexes = await db.customSelect("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'game_events'").map((r) => r.read<String>('name')).get();
    expect(indexes, contains('game_events_kid'));
    expect((await db.select(db.gameEvents).get()).single.id, 'g1');
  });

  test('version 5 → 6: game events gain the index the ladders read; rows stay', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-schema');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/dearth.db');

    var db = DearthDb(NativeDatabase(file));
    await db.into(db.gameEvents).insert(GameEventsCompanion.insert(id: 'g1', profileId: const Value('ava'), game: const Value('dots')));
    await db.customStatement('DROP INDEX game_events_ladder');
    await db.customStatement('PRAGMA user_version = 5');
    await db.close();

    // Twice: a Hub put back to version 5 for a while keeps the index.
    for (var i = 0; i < 2; i++) {
      db = DearthDb(NativeDatabase(file));
      final indexes = await db.customSelect("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'game_events'").map((r) => r.read<String>('name')).get();
      expect(indexes, containsAll(['game_events_kid', 'game_events_ladder']));
      expect((await db.select(db.gameEvents).get()).single.id, 'g1');
      await db.customStatement('PRAGMA user_version = 5');
      await db.close();
    }
  });

  test('version 3 → 4: an event from Google knows which calendar it is in, a Hub put back to 3 for a while too', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-schema');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/dearth.db');

    final db = DearthDb(NativeDatabase(file));
    await db.into(db.events).insert(EventsCompanion.insert(id: 'google', sourceId: const Value('alex'), remoteId: const Value('g1')));
    await db.into(db.events).insert(EventsCompanion.insert(id: 'wall', sourceId: const Value('family')));
    await db.customStatement('ALTER TABLE events DROP COLUMN remote_source_id');
    await db.customStatement('PRAGMA user_version = 3');
    await db.close();

    Future<Map<String, String?>> upgraded() async {
      final db = DearthDb(NativeDatabase(file));
      final found = {for (final e in await db.select(db.events).get()) e.id: e.remoteSourceId};
      await db.customStatement("UPDATE events SET source_id = 'sam' WHERE id = 'google'"); // moved on the wall since
      await db.customStatement('PRAGMA user_version = 3');
      await db.close();
      return found;
    }

    expect(await upgraded(), {'google': 'alex', 'wall': null});
    expect(await upgraded(), {'google': 'alex', 'wall': null});
  });

  test('version 4 → 5: pictures are known by every address, and count as opened today', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-schema');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/dearth.db');

    var db = DearthDb(NativeDatabase(file));
    Future<void> blob(String sha, String? origin, int createdMs) =>
        db.into(db.blobs).insert(BlobsCompanion.insert(sha: sha, mime: 'image/jpeg', bytes: 1, origin: Value(origin), createdMs: createdMs));
    await blob('new', 'https://a.example/1', 2);
    await blob('old', 'https://a.example/1', 1);
    await blob('upload', null, 1);
    await db.customStatement('DROP TABLE blob_origins');
    await db.customStatement('ALTER TABLE blobs DROP COLUMN last_read_ms');
    await db.customStatement('PRAGMA user_version = 4');
    await db.close();

    final before = DateTime.now().millisecondsSinceEpoch - 1000;
    // Twice: a Hub put back to version 4 for a while keeps the table and column.
    for (var i = 0; i < 2; i++) {
      db = DearthDb(NativeDatabase(file));
      expect({for (final o in await db.select(db.blobOrigins).get()) o.origin: o.sha}, {'https://a.example/1': 'new'}, reason: 'the newest wins');
      final blobs = await db.select(db.blobs).get();
      expect(blobs, hasLength(3));
      expect([for (final b in blobs) b.lastReadMs], everyElement(greaterThanOrEqualTo(before)));
      final indexes = await db.customSelect("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'blob_origins'").map((r) => r.read<String>('name')).get();
      expect(indexes, contains('blob_origins_sha'));
      await db.customStatement('PRAGMA user_version = 4');
      await db.close();
    }
  });

  test('version 6 → 7: the op log gains its compaction and outbox indexes; rows stay', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-schema');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/dearth.db');
    var db = DearthDb(NativeDatabase(file));
    await db.into(db.opLog).insert(OpLogCompanion.insert(opId: 'op1', tbl: 'events', rowId: 'e1', opJson: '{}', deviceId: 'd1', receivedMs: 1));
    await db.customStatement('DROP INDEX op_log_tbl_seq');
    await db.customStatement('DROP INDEX op_log_received');
    await db.customStatement('PRAGMA user_version = 6');
    await db.close();
    db = DearthDb(NativeDatabase(file));
    addTearDown(db.close);
    final indexes = await db.customSelect("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'op_log'").map((r) => r.read<String>('name')).get();
    expect(indexes, containsAll(['op_log_row', 'op_log_tbl_seq', 'op_log_received']));
    expect((await db.select(db.opLog).get()).single.opId, 'op1');
  });

  test('version 7 → 8: chore instances gain frozen reward terms; rows stay', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-schema');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/dearth.db');
    var db = DearthDb(NativeDatabase(file));
    await db.into(db.choreInstances).insert(ChoreInstancesCompanion.insert(id: 'ci1', choreId: const Value('c1'), date: const Value('2026-12-27'), status: const Value('done')));
    for (final col in ['reward_stars', 'reward_jar', 'reward_sticker', 'reward_needs_approval']) {
      await db.customStatement('ALTER TABLE chore_instances DROP COLUMN $col');
    }
    await db.customStatement('PRAGMA user_version = 7');
    await db.close();

    // Twice: a Hub put back to version 7 for a while keeps the columns.
    for (var i = 0; i < 2; i++) {
      db = DearthDb(NativeDatabase(file));
      final cols = await db.customSelect("SELECT name FROM pragma_table_info('chore_instances')").map((r) => r.read<String>('name')).get();
      expect(cols, containsAll(['reward_stars', 'reward_jar', 'reward_sticker', 'reward_needs_approval']));
      final row = await (db.select(db.choreInstances)..where((t) => t.id.equals('ci1'))).getSingleOrNull();
      expect(row, isNotNull);
      expect((row!.choreId, row.status, row.rewardStars), ('c1', 'done', null));
      await db.customStatement('PRAGMA user_version = 7');
      await db.close();
    }
  });

  test('version 7 → 8: partially present frozen reward columns are each added; retained values stay', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-schema');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/dearth.db');
    var db = DearthDb(NativeDatabase(file));
    await db.into(db.choreInstances).insert(ChoreInstancesCompanion.insert(
          id: 'ci-partial',
          choreId: const Value('c1'),
          date: const Value('2026-12-27'),
          status: const Value('done'),
          rewardJar: const Value(2),
          rewardSticker: const Value(true),
        ));
    // A Hub put back to version 7 after only some columns were added.
    await db.customStatement('ALTER TABLE chore_instances DROP COLUMN reward_stars');
    await db.customStatement('ALTER TABLE chore_instances DROP COLUMN reward_needs_approval');
    await db.customStatement('PRAGMA user_version = 7');
    await db.close();

    db = DearthDb(NativeDatabase(file));
    addTearDown(db.close);
    final cols = await db.customSelect("SELECT name FROM pragma_table_info('chore_instances')").map((r) => r.read<String>('name')).get();
    expect(cols, containsAll(['reward_stars', 'reward_jar', 'reward_sticker', 'reward_needs_approval']));
    final row = await (db.select(db.choreInstances)..where((t) => t.id.equals('ci-partial'))).getSingle();
    expect((row.choreId, row.status), ('c1', 'done'));
    expect((row.rewardStars, row.rewardJar, row.rewardSticker, row.rewardNeedsApproval), (null, 2, true, null), reason: 'existing frozen terms survive; missing columns are added');
  });
}
