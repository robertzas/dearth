import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';

const _admin = {'x-dearth-admin': 'test-admin'};

class _FlakyRestoreBackups extends HubBackups {
  _FlakyRestoreBackups(super.db, super.jobs, {required super.dir, super.blobDir, super.clock, this.failures = 0, required this.now});
  final DateTime Function() now;
  int failures;

  @override
  Future<Map<String, Object?>> testRestore(File backup) async {
    if (failures > 0) {
      failures--;
      return {'ms': now().millisecondsSinceEpoch, 'ok': false, 'file': p.basename(backup.path), 'error': 'drill failed'};
    }
    return super.testRestore(backup);
  }
}

HubConfig _config(String dir, {String? copyDir}) =>
    HubConfig(dataDir: dir, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, adminPassword: 'test-admin', jobsEnabled: false, backupCopyDir: copyDir);

int _userVersion(String path) {
  final db = raw.sqlite3.open(path);
  try {
    return db.userVersion;
  } finally {
    db.close();
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('dearth-backup-test'));
  tearDown(() => dir.delete(recursive: true));

  test('SPEC §8.7: 14 dailies, then the newest backup of each of the 8 weeks before them', () {
    final start = DateTime.utc(2026, 8, 1, 9, 30);
    final files = [for (var i = 0; i < 120; i++) BackupFile(File('/b/$i.db'), 'nightly', start.add(Duration(days: i)))];
    final keep = keepNightlies(files);
    expect(keep, hasLength(22));
    final newestFirst = files.reversed.toList();
    expect(newestFirst.take(14).every((f) => keep.contains(f.file.path)), isTrue);
    final weeklies = newestFirst.skip(14).where((f) => keep.contains(f.file.path)).toList();
    expect(weeklies, hasLength(8));
    expect(weeklies.every((f) => f.at.weekday == DateTime.sunday), isTrue, reason: 'the newest of each Monday–Sunday week');
    expect(weeklies.map((f) => f.at).toSet(), hasLength(8));
    // Fewer than 14: every one is kept.
    expect(keepNightlies(files.take(10).toList()), hasLength(10));
    // Names carry the instant, to the second.
    final at = DateTime.utc(2026, 12, 7, 10, 30, 5);
    final parsed = BackupFile.parse(File(BackupFile.nameFor('nightly', at)))!;
    expect((parsed.kind, parsed.at), ('nightly', at));
    expect(BackupFile.parse(File('dearth-nightly-2026-12-07T10-30-05.db.part')), isNull, reason: 'a backup cut short is not a backup');
  });

  test('SPEC §8.7 restore drill: the nightly backup restores with its rows, lands off the box with the blobs, and shows in the status', () async {
    final copy = Directory(p.join(dir.path, 'nas'))..createSync();
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data'), copyDir: copy.path));
    try {
      final ctx = hub.context;
      final blob = await ctx.blobs.put(utf8.encode('a recorded chore'), mime: 'audio/mp4');
      expect(ctx.backups.due, isTrue, reason: 'no backup yet');
      await ctx.backups.nightly();
      expect(ctx.backups.due, isFalse, reason: 'a rerun or a restart does not make a second one');

      final local = BackupFile.list(ctx.config.backupDir, kind: 'nightly').single;
      final offBox = File(p.join(copy.path, p.basename(local.file.path)));
      expect(offBox.existsSync(), isTrue);
      expect(File(p.join(copy.path, 'blobs', blob.sha.substring(0, 2), blob.sha)).readAsStringSync(), 'a recorded chore');

      // A restore by hand (wiki → Backups): the copy opens as a Hub database with the household and its blobs.
      final restored = DearthDb(NativeDatabase(offBox));
      expect((await restored.select(restored.households).get()).single.id, Ids.household);
      expect([for (final b in await restored.select(restored.blobs).get()) b.sha], contains(blob.sha));
      await restored.close();

      final r = await http.get(Uri.parse('http://127.0.0.1:${hub.port}/api/admin/status'), headers: _admin);
      final status = (jsonDecode(r.body) as Map<String, Object?>)['backups']! as Map<String, Object?>;
      expect(status['count'], 1);
      expect(status['lastKind'], 'nightly');
      expect(status['lastMs'], local.at.millisecondsSinceEpoch);
      expect(status.containsKey('error'), isFalse);
      final copied = status['copy']! as Map<String, Object?>;
      expect((copied['ok'], copied['blobsAdded']), (true, 1));
      final restore = status['restore']! as Map<String, Object?>;
      expect(restore['ok'], isTrue, reason: '${restore['error']}');
      expect(restore['rows']! as int, greaterThan(0));
      expect(Directory(p.join(ctx.config.backupDir, '.restore-test')).existsSync(), isFalse, reason: 'the test restore cleans up');

      // Back up now: kept apart from the nightlies.
      final now = await http.post(Uri.parse('http://127.0.0.1:${hub.port}/api/admin/backup'), headers: _admin);
      expect(now.statusCode, 200, reason: now.body);
      expect(BackupFile.list(ctx.config.backupDir, kind: 'manual'), hasLength(1));
      expect(BackupFile.list(ctx.config.backupDir, kind: 'nightly'), hasLength(1));
    } finally {
      await hub.stop();
    }
  });

  test('a missing off-box folder and a broken backup are reported, and the restore test runs weekly', () async {
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data')), inMemory: true);
    try {
      var now = DateTime.utc(2026, 12, 7, 10, 30);
      final notMounted = p.join(dir.path, 'not-mounted');
      final backups = HubBackups(hub.db, hub.context.jobs, dir: p.join(dir.path, 'b'), copyDir: notMounted, blobDir: hub.context.config.blobDir, clock: () => now);
      await expectLater(backups.nightly(), throwsA(isA<StateError>().having((e) => e.message, 'message', contains('Off-box copy failed'))));
      var s = await backups.status();
      final copied = s['copy']! as Map<String, Object?>;
      expect(copied['ok'], isFalse);
      expect('${copied['error']}', contains('not mounted'));
      expect(Directory(notMounted).existsSync(), isFalse, reason: 'it never fills the container’s own disk instead');
      expect((s['nightly']! as Map<String, Object?>)['lastMs'], isNotNull);
      expect((s['nightly']! as Map<String, Object?>)['due'], isTrue, reason: 'the failed copy keeps maintenance due for its retry (OPS-2)');
      final firstTest = (s['restore']! as Map<String, Object?>)['ms'];

      now = now.add(const Duration(hours: 19));
      expect(backups.due, isTrue, reason: 'the copy still needs its retry');
      now = now.add(const Duration(hours: 2));
      expect(backups.due, isTrue);
      await expectLater(backups.nightly(), throwsA(isA<StateError>()));
      s = await backups.status();
      expect((s['restore']! as Map<String, Object?>)['ms'], firstTest, reason: 'a passed test restore waits a week');
      expect(s['count'], 2);

      final bad = File(p.join(dir.path, 'bad.db'))..writeAsStringSync('not a database');
      final result = await backups.testRestore(bad);
      expect(result['ok'], isFalse);
      expect(result['error'], isNotNull);
    } finally {
      await hub.stop();
    }
  });

  test('OPS-2: an off-box copy repairs a same-length corrupt blob and the restored bytes are valid', () async {
    final copy = Directory(p.join(dir.path, 'nas'))..createSync();
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data'), copyDir: copy.path), inMemory: true);
    late String sha;
    try {
      final backupDir = p.join(dir.path, 'b');
      var now = DateTime.utc(2026, 12, 7, 10, 30);
      final backups = HubBackups(hub.db, hub.context.jobs, dir: backupDir, copyDir: copy.path, blobDir: hub.context.config.blobDir, clock: () => now);
      const good = 'a recorded chore';
      final blob = await hub.context.blobs.put(utf8.encode(good), mime: 'audio/mp4');
      sha = blob.sha;
      await hub.context.kernel.upsert('photo_items', 'p1', {
        'source_id': 's1',
        'remote_id': 'r1',
        'blob_ref': sha,
      });
      await backups.nightly();
      final target = File(p.join(copy.path, 'blobs', sha.substring(0, 2), sha));
      expect(target.readAsStringSync(), good);
      var copyState = (await backups.status())['copy']! as Map<String, Object?>;
      expect(copyState['blobsAdded'], 1);

      const corrupt = 'X recorded chore';
      expect(corrupt.length, good.length);
      target.writeAsStringSync(corrupt);

      now = now.add(const Duration(hours: 21));
      await backups.nightly();
      expect(target.readAsStringSync(), good, reason: 'the same-length corrupt off-box blob is repaired');
      copyState = (await backups.status())['copy']! as Map<String, Object?>;
      expect(copyState['ok'], isTrue);
      expect(copyState['blobsAdded'], 1, reason: 'the repaired blob was copied again');
      final restoreState = (await backups.status())['restore']! as Map<String, Object?>;
      expect(restoreState['ok'], isTrue, reason: '${restoreState['error']}');
    } finally {
      await hub.stop();
    }

    final latest = BackupFile.list(copy.path, kind: 'nightly').first;
    final fresh = p.join(dir.path, 'restored');
    final summary = await restoreBackup(_config(fresh), latest.file.path, blobsDir: p.join(copy.path, 'blobs'));
    expect(summary['missingBlobs'], 0);
    final restored = File(p.join(fresh, 'blobs', sha.substring(0, 2), sha));
    expect(restored.readAsStringSync(), 'a recorded chore');
  });

  test('OPS-2: a failed off-box copy retries after 1 h without writing a second nightly', () async {
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data')), inMemory: true);
    try {
      var now = DateTime.utc(2026, 12, 7, 10, 30);
      final backupDir = p.join(dir.path, 'b');
      final copyDir = p.join(dir.path, 'nas-late');
      final backups = HubBackups(hub.db, hub.context.jobs, dir: backupDir, copyDir: copyDir, blobDir: hub.context.config.blobDir, clock: () => now);
      final job = MaintenanceJob(hub.context.kernel, hub.context.blobs, backups, clock: () => now);
      await expectLater(job.run(), throwsA(isA<StateError>().having((e) => e.message, 'message', contains('Off-box copy failed'))));
      expect(BackupFile.list(backupDir, kind: 'nightly'), hasLength(1));
      expect(job.nextDelay(), const Duration(hours: 1), reason: 'failed backup work backs off for an hour');
      expect(backups.due, isTrue);
      final afterRestart = HubBackups(hub.db, hub.context.jobs, dir: backupDir, copyDir: copyDir, blobDir: hub.context.config.blobDir, clock: () => now);
      expect(await afterRestart.dueNow, isTrue, reason: 'pending retry is read from job_states after a restart');

      Directory(copyDir).createSync();
      now = now.add(const Duration(hours: 1));
      await job.run();
      expect(BackupFile.list(backupDir, kind: 'nightly'), hasLength(1), reason: 'the retry copies the newest nightly; it never writes a second one');
      final status = await backups.status();
      expect((status['copy']! as Map<String, Object?>)['ok'], isTrue);
      expect((status['restore']! as Map<String, Object?>)['ok'], isTrue);
      expect((status['nightly']! as Map<String, Object?>)['due'], isFalse);
      expect(job.nextDelay(), isNot(const Duration(hours: 1)));
    } finally {
      await hub.stop();
    }
  });

  test('OPS-2: a failed restore drill retries after 1 h without writing a second nightly', () async {
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data')), inMemory: true);
    try {
      var now = DateTime.utc(2026, 12, 7, 10, 30);
      final backupDir = p.join(dir.path, 'b');
      final backups = _FlakyRestoreBackups(
        hub.db,
        hub.context.jobs,
        dir: backupDir,
        blobDir: hub.context.config.blobDir,
        clock: () => now,
        now: () => now,
        failures: 1,
      );
      final job = MaintenanceJob(hub.context.kernel, hub.context.blobs, backups, clock: () => now);
      await expectLater(job.run(), throwsA(isA<StateError>().having((e) => e.message, 'message', contains('Restore test failed'))));
      expect(BackupFile.list(backupDir, kind: 'nightly'), hasLength(1));
      expect(job.nextDelay(), const Duration(hours: 1));
      expect(await backups.dueNow, isTrue);

      now = now.add(const Duration(hours: 1));
      await job.run();
      expect(BackupFile.list(backupDir, kind: 'nightly'), hasLength(1), reason: 'the retry reruns only the drill on the newest nightly');
      final status = await backups.status();
      expect((status['restore']! as Map<String, Object?>)['ok'], isTrue);
      expect((status['nightly']! as Map<String, Object?>)['due'], isFalse);
      expect(job.nextDelay(), isNot(const Duration(hours: 1)));
    } finally {
      await hub.stop();
    }
  });

  test('OPS-2: restore drill restores DB + blobs into a fresh directory and keeps .before-restore', () async {
    final data1 = p.join(dir.path, 'data1');
    final copy = Directory(p.join(dir.path, 'nas'))..createSync();
    final hub = await DearthHub.start(_config(data1, copyDir: copy.path));
    final blob = await hub.context.blobs.put(utf8.encode('photo bytes'), mime: 'image/jpeg');
    await hub.context.backups.nightly();
    await hub.stop();
    final offBoxBackup = BackupFile.list(copy.path, kind: 'nightly').single;

    // A second, live-looking database in the target data directory must be kept.
    final data2 = p.join(dir.path, 'data2');
    Directory(data2).createSync(recursive: true);
    final old = File(p.join(data2, 'dearth.db'))..writeAsStringSync('old placeholder');
    final cfg = _config(data2);
    // Copy a real database there so the restore has something to keep.
    File(p.join(data1, 'dearth.db')).copySync(old.path);

    final offBoxDir = p.join(copy.path, 'blobs', blob.sha.substring(0, 2));
    expect(Directory(offBoxDir).existsSync(), isTrue);
    final result = await restoreBackup(
      HubConfig(dataDir: data2, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, adminPassword: 'test-admin', jobsEnabled: false),
      offBoxBackup.file.path,
      blobsDir: p.join(copy.path, 'blobs'),
    );
    expect(result['schema'], DearthDb.currentSchemaVersion);
    expect(result['missingBlobs'], 0);
    expect(File(p.join(data2, 'dearth.db.before-restore')).existsSync(), isTrue);
    final restoredDb = DearthDb(NativeDatabase(File(cfg.dbPath)));
    expect((await restoredDb.select(restoredDb.households).get()).single.id, Ids.household);
    await restoredDb.close();
    expect(File(p.join(data2, 'blobs', blob.sha.substring(0, 2), blob.sha)).readAsStringSync(), 'photo bytes');
  });

  test('OPS-2: a backup missing referenced blobs is refused without touching the live database', () async {
    final data = p.join(dir.path, 'data');
    final hub = await DearthHub.start(_config(data));
    final blob = await hub.context.blobs.put(utf8.encode('photo bytes'), mime: 'image/jpeg');
    await hub.context.kernel.upsert('photo_items', 'p1', {'source_id': 's1', 'remote_id': 'r1', 'blob_ref': blob.sha});
    final backup = await hub.context.backups.manual();
    await hub.stop();
    final fresh = p.join(dir.path, 'fresh');
    Directory(fresh).createSync();
    final target = File(p.join(fresh, 'dearth.db'))..writeAsStringSync('keep me');
    await expectLater(
      restoreBackup(
        HubConfig(dataDir: fresh, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, adminPassword: 'test-admin', jobsEnabled: false),
        backup.path,
      ),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('missing'))),
    );
    expect(target.readAsStringSync(), 'keep me');
  });

  test('OPS-2: a leftover .part pre-migration snapshot is ignored and an interrupted snapshot does not look good', () async {
    final dbPath = p.join(dir.path, 'dearth.db');
    final backupDir = p.join(dir.path, 'backups');
    final db = openHubDatabase(path: dbPath);
    await db.select(db.households).get();
    await db.close();
    Directory(backupDir).createSync(recursive: true);
    File(p.join(backupDir, 'dearth-premigration-2026-01-01T00-00-00.db.part')).writeAsStringSync('partial');
    expect(BackupFile.list(backupDir, kind: 'premigration'), isEmpty);
    raw.sqlite3.open(dbPath)
      ..execute('PRAGMA user_version = ${DearthDb.currentSchemaVersion - 1}')
      ..close();
    final snapshot = snapshotBeforeMigration(dbPath, backupDir);
    expect(snapshot, isNotNull);
    expect(File('${snapshot!.path}.part').existsSync(), isFalse);
    expect(_userVersion(snapshot.path), DearthDb.currentSchemaVersion - 1);
  });

  test('SPEC §8.7: a database at an older schema is copied before the upgrade', () async {
    final dbPath = p.join(dir.path, 'dearth.db');
    final backupDir = p.join(dir.path, 'backups');
    var db = openHubDatabase(path: dbPath, backupDir: backupDir);
    await db.select(db.households).get();
    await db.close();
    expect(BackupFile.list(backupDir), isEmpty, reason: 'a new or current database has nothing to save');

    raw.sqlite3.open(dbPath)
      ..execute('PRAGMA user_version = ${DearthDb.currentSchemaVersion - 1}')
      ..close();
    db = openHubDatabase(path: dbPath, backupDir: backupDir);
    await db.select(db.households).get();
    await db.close();
    final snapshot = BackupFile.list(backupDir, kind: 'premigration').single;
    expect(_userVersion(snapshot.file.path), DearthDb.currentSchemaVersion - 1);
    expect(_userVersion(dbPath), DearthDb.currentSchemaVersion);
  });

  test('SPEC §14.3: the nightly work runs at 03:30 household time', () {
    // 10:00 in Denver (UTC−7 in December).
    expect(MaintenanceJob.untilNext(HouseholdTime.named('America/Denver', clock: () => DateTime.utc(2026, 12, 7, 17))), const Duration(hours: 17, minutes: 30));
    // 03:00 there: half an hour.
    expect(MaintenanceJob.untilNext(HouseholdTime.named('America/Denver', clock: () => DateTime.utc(2026, 12, 8, 10))), const Duration(minutes: 30));
  });
}
