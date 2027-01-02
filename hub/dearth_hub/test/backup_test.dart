import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_hub/src/posix_perm.dart';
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
  Future<Map<String, Object?>> testRestore(File backup, {bool Function()? shouldStop}) async {
    if (failures > 0) {
      failures--;
      return {'ms': now().millisecondsSinceEpoch, 'ok': false, 'file': p.basename(backup.path), 'error': 'drill failed'};
    }
    return super.testRestore(backup, shouldStop: shouldStop);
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

  test('OPS-2: concurrent backups at the same fixed clock get unique parts and final names', () async {
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data')), inMemory: true);
    try {
      await hub.context.kernel.upsert('notes', 'n1', {'body': 'backup content'});
      final backupDir = p.join(dir.path, 'b');
      final now = DateTime.utc(2026, 12, 7, 10, 30, 5);
      final files = await Future.wait([
        writeBackup(hub.db, backupDir, kind: 'manual', now: now),
        writeBackup(hub.db, backupDir, kind: 'manual', now: now),
      ]);
      expect({for (final f in files) f.path}, hasLength(2), reason: 'concurrent attempts never share a destination');
      expect({for (final f in files) p.basename(f.path)}, {
        'dearth-manual-2026-12-07T10-30-05.db',
        'dearth-manual-2026-12-07T10-30-05-2.db',
      });
      for (final f in files) {
        final check = raw.sqlite3.open(f.path, mode: raw.OpenMode.readOnly);
        try {
          final verdict = check.select('PRAGMA integrity_check').map((r) => '${r.values.first}').join('; ');
          expect(verdict, 'ok', reason: p.basename(f.path));
          expect(check.select("SELECT body FROM notes WHERE id = 'n1'").single['body'], 'backup content');
        } finally {
          check.close();
        }
        if (!Platform.isWindows) expect(f.statSync().mode & 0x1FF, 0x180, reason: '${p.basename(f.path)} is 0600');
      }
      final leftovers = Directory(backupDir).listSync().whereType<File>().where((f) {
        final name = p.basename(f.path);
        return name.contains('.part') || name.endsWith('.lock');
      }).toList();
      expect(leftovers, isEmpty, reason: 'no temporary part or reservation lock is left behind');
      expect(BackupFile.list(backupDir, kind: 'manual').map((b) => b.file.path).toSet(), {for (final f in files) f.path});
    } finally {
      await hub.stop();
    }
  });

  test('OPS-2: createPrivateFile is exclusive, 0600, and refuses a dangling symlink without creating its target', () async {
    if (Platform.isWindows) return;
    final root = await Directory.systemTemp.createTemp('dearth-private-create');
    addTearDown(() => root.delete(recursive: true));
    final target = p.join(root.path, 'outside-target');
    final link = Link(p.join(root.path, 'link'))..createSync(target);
    expect(createPrivateFile(link.path), isFalse, reason: 'O_EXCL|O_NOFOLLOW refuses the symlink');
    expect(File(target).existsSync(), isFalse, reason: 'the dangling symlink target is never created');
    final real = p.join(root.path, 'private');
    expect(createPrivateFile(real), isTrue);
    expect(File(real).statSync().mode & 0x1FF, 0x180, reason: 'created 0600 atomically');
    expect(createPrivateFile(real), isFalse, reason: 'existing files are never reused or truncated');
  });

  test('OPS-2: off-box copy ignores a dangling symlink at the old fixed .part path', () async {
    if (Platform.isWindows) return;
    final copy = Directory(p.join(dir.path, 'nas'))..createSync();
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data'), copyDir: copy.path), inMemory: true);
    try {
      final now = DateTime.utc(2026, 12, 7, 10, 30);
      final backupDir = p.join(dir.path, 'b');
      final backups = HubBackups(hub.db, hub.context.jobs, dir: backupDir, copyDir: copy.path, blobDir: hub.context.config.blobDir, clock: () => now);
      final blob = await hub.context.blobs.put(utf8.encode('off-box private blob'), mime: 'audio/mp4');
      final outside = p.join(dir.path, 'outside-target');
      final backupName = BackupFile.nameFor('nightly', now);
      Link(p.join(copy.path, '$backupName.part')).createSync(outside);
      final shard = Directory(p.join(copy.path, 'blobs', blob.sha.substring(0, 2)))..createSync(recursive: true);
      Link(p.join(shard.path, '${blob.sha}.part')).createSync(outside);

      await backups.nightly();

      expect(File(p.join(copy.path, backupName)).existsSync(), isTrue);
      final copiedBackup = File(p.join(copy.path, backupName));
      expect(FileSystemEntity.isLinkSync(copiedBackup.path), isFalse, reason: 'the final backup is a regular file, not the old symlink');
      expect(copiedBackup.lengthSync(), greaterThan(0));
      final copiedBlob = File(p.join(copy.path, 'blobs', blob.sha.substring(0, 2), blob.sha));
      expect(copiedBlob.readAsStringSync(), 'off-box private blob');
      expect(File(outside).existsSync(), isFalse, reason: 'the planted dangling symlink target was never created');
    } finally {
      await hub.stop();
    }
  });

  test('OPS-2: concurrent off-box copies use unique temp parts and both succeed', () async {
    final copy = Directory(p.join(dir.path, 'nas'))..createSync();
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data'), copyDir: copy.path), inMemory: true);
    try {
      final now = DateTime.utc(2026, 12, 7, 10, 30);
      final backupDir = p.join(dir.path, 'b');
      final content = 'concurrent blob bytes' * 256;
      final blob = await hub.context.blobs.put(utf8.encode(content), mime: 'application/octet-stream');
      final backup = await writeBackup(hub.db, backupDir, kind: 'nightly', now: now);
      final jobs = hub.context.jobs;
      await jobs.write(HubBackups.stateId, data: {
        'copy': {'ok': false, 'error': 'previous failure'},
        'restore': {'ms': now.millisecondsSinceEpoch, 'ok': true, 'file': p.basename(backup.path), 'rows': 1},
      });
      final backups = [
        for (var i = 0; i < 2; i++) HubBackups(hub.db, jobs, dir: backupDir, copyDir: copy.path, blobDir: hub.context.config.blobDir, clock: () => now),
      ];
      final reached = [Completer<void>(), Completer<void>()];
      final release = Completer<void>();
      for (var i = 0; i < backups.length; i++) {
        backups[i].debugPauseAt = (phase) async {
          if (phase == 'copy:${blob.sha}' && !reached[i].isCompleted) {
            reached[i].complete();
            await release.future;
          }
        };
      }
      final running = [for (final b in backups) b.nightly()];
      await Future.wait(reached.map((c) => c.future)).timeout(const Duration(seconds: 10));
      release.complete();
      await Future.wait(running).timeout(const Duration(seconds: 10));

      final copiedBlob = File(p.join(copy.path, 'blobs', blob.sha.substring(0, 2), blob.sha));
      expect(copiedBlob.readAsStringSync(), content);
      expect(File(p.join(copy.path, p.basename(backup.path))).existsSync(), isTrue);
      final leftovers = Directory(copy.path).listSync(recursive: true).whereType<File>().where((f) => p.basename(f.path).contains('.part')).toList();
      expect(leftovers, isEmpty, reason: 'no temporary part is left behind: ${leftovers.map((f) => f.path)}');
    } finally {
      await hub.stop();
    }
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

  test('OPS-2: stop during a paused off-box copy leaves copy/restore pending and retries without a second backup', () async {
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data')), inMemory: true);
    try {
      var now = DateTime.utc(2026, 12, 7, 10, 30);
      final backupDir = p.join(dir.path, 'b');
      final copyDir = Directory(p.join(dir.path, 'nas'))..createSync();
      final blob = await hub.context.blobs.put(utf8.encode('off-box blob'), mime: 'audio/mp4');
      await hub.context.kernel.upsert('notes', 'n1', {'body': 'hi', 'blob_ref': blob.sha});
      final backups = HubBackups(hub.db, hub.context.jobs, dir: backupDir, copyDir: copyDir.path, blobDir: hub.context.config.blobDir, clock: () => now);
      final reached = Completer<void>();
      final release = Completer<void>();
      backups.debugPauseAt = (phase) async {
        if (phase == 'copy' && !reached.isCompleted) {
          reached.complete();
          await release.future;
        }
      };
      var stop = false;
      final future = backups.nightly(shouldStop: () => stop);
      await reached.future;
      stop = true;
      release.complete();
      await expectLater(future, throwsA(isA<StateError>().having((e) => e.message, 'message', contains('interrupted by shutdown'))));

      var status = await backups.status();
      var copied = status['copy']! as Map<String, Object?>;
      expect(copied['ok'], isFalse);
      expect('${copied['error']}', contains('interrupted'));
      final restored = status['restore']! as Map<String, Object?>;
      expect(restored['ok'], isFalse);
      expect('${restored['error']}', contains('interrupted'));
      expect(BackupFile.list(backupDir, kind: 'nightly'), hasLength(1));
      expect(backups.due, isTrue, reason: 'an interrupted copy/restore stays due for retry');

      // Retry after the interruption: no second backup, and both steps pass.
      backups.debugPauseAt = null;
      now = now.add(const Duration(hours: 1));
      await backups.nightly();
      expect(BackupFile.list(backupDir, kind: 'nightly'), hasLength(1));
      status = await backups.status();
      copied = status['copy']! as Map<String, Object?>;
      expect(copied['ok'], isTrue);
      expect((status['restore']! as Map<String, Object?>)['ok'], isTrue);
      expect(backups.due, isFalse);
    } finally {
      await hub.stop();
    }
  });

  test('OPS-2: stop during a paused restore drill leaves it pending and retryable', () async {
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data')), inMemory: true);
    try {
      final now = DateTime.utc(2026, 12, 7, 10, 30);
      final backupDir = p.join(dir.path, 'b');
      await writeBackup(hub.db, backupDir, kind: 'nightly', now: now);
      await hub.context.jobs.write(HubBackups.stateId, data: {
        'restore': {'ms': 0, 'ok': false, 'error': 'previous drill failed'},
      });
      final backups = HubBackups(hub.db, hub.context.jobs, dir: backupDir, blobDir: hub.context.config.blobDir, clock: () => now);
      final reached = Completer<void>();
      final release = Completer<void>();
      backups.debugPauseAt = (phase) async {
        if (phase == 'restore' && !reached.isCompleted) {
          reached.complete();
          await release.future;
        }
      };
      var stop = false;
      final future = backups.nightly(shouldStop: () => stop);
      await reached.future;
      stop = true;
      release.complete();
      await expectLater(future, throwsA(isA<StateError>().having((e) => e.message, 'message', contains('interrupted by shutdown'))));
      final status = await backups.status();
      final restore = status['restore']! as Map<String, Object?>;
      expect(restore['ok'], isFalse);
      expect('${restore['error']}', contains('interrupted'));
      expect(BackupFile.list(backupDir, kind: 'nightly'), hasLength(1));
      expect(backups.due, isTrue);
      expect(Directory(p.join(backupDir, '.restore-test')).existsSync(), isFalse);

      backups.debugPauseAt = null;
      await backups.nightly();
      expect(BackupFile.list(backupDir, kind: 'nightly'), hasLength(1));
      expect((await backups.status())['restore']! as Map<String, Object?>, containsPair('ok', true));
    } finally {
      await hub.stop();
    }
  });

  test('OPS-2: MaintenanceJob honors stop during backup and preserves its pending retry state', () async {
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data')), inMemory: true);
    try {
      var now = DateTime.utc(2026, 12, 7, 10, 30);
      final backupDir = p.join(dir.path, 'b');
      final copyDir = p.join(dir.path, 'nas-late');
      final backups = HubBackups(hub.db, hub.context.jobs, dir: backupDir, copyDir: copyDir, blobDir: hub.context.config.blobDir, clock: () => now);
      final job = MaintenanceJob(hub.context.kernel, hub.context.blobs, backups, clock: () => now);

      // First failure sets the 1 h retry backoff.
      await expectLater(job.run(), throwsA(isA<StateError>()));
      expect(job.nextDelay(), const Duration(hours: 1));
      Directory(copyDir).createSync();
      final reached = Completer<void>();
      final release = Completer<void>();
      backups.debugPauseAt = (phase) async {
        if (phase == 'copy' && !reached.isCompleted) {
          reached.complete();
          await release.future;
        }
      };
      now = now.add(const Duration(hours: 1));
      final running = job.run();
      await reached.future;
      job.requestStop();
      release.complete();
      await running.timeout(const Duration(seconds: 5));
      expect(job.nextDelay(), const Duration(hours: 1), reason: 'stopping does not clear the pending retry backoff');
      final status = await backups.status();
      expect((status['copy']! as Map<String, Object?>)['ok'], isFalse);
      expect(await backups.dueNow, isTrue);
      expect(BackupFile.list(backupDir, kind: 'nightly'), hasLength(1));
    } finally {
      await hub.stop();
    }
  });

  test('OPS-2: backups, off-box copies and pre-migration snapshots are private on POSIX and tighten existing files', () async {
    if (Platform.isWindows) return;
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data')), inMemory: true);
    try {
      final now = DateTime.utc(2026, 12, 7, 10, 30);
      final backupDir = Directory(p.join(dir.path, 'b'))..createSync();
      final copyDir = Directory(p.join(dir.path, 'nas'))..createSync();
      // Simulate files created by an older permissive version.
      final oldFile = File(p.join(backupDir.path, BackupFile.nameFor('nightly', now.subtract(const Duration(days: 30)))))..writeAsStringSync('old');
      Process.runSync('chmod', ['755', backupDir.path]);
      Process.runSync('chmod', ['644', oldFile.path]);
      final blob = await hub.context.blobs.put(utf8.encode('private blob'), mime: 'audio/mp4');
      final backups = HubBackups(hub.db, hub.context.jobs, dir: backupDir.path, copyDir: copyDir.path, blobDir: hub.context.config.blobDir, clock: () => now);
      await backups.nightly();
      expect(backupDir.statSync().mode & 0x1FF, 0x1C0, reason: 'backup folder is 0700');
      expect(oldFile.statSync().mode & 0x1FF, 0x180, reason: 'existing backup file tightened');
      final fresh = BackupFile.list(backupDir.path, kind: 'nightly').first.file;
      expect(fresh.statSync().mode & 0x1FF, 0x180, reason: 'VACUUM INTO backup is 0600');
      expect(copyDir.statSync().mode & 0x1FF, 0x1C0, reason: 'off-box folder tightened to 0700');
      final offBox = File(p.join(copyDir.path, p.basename(fresh.path)));
      expect(offBox.statSync().mode & 0x1FF, 0x180, reason: 'off-box backup is 0600');
      final offBoxBlob = File(p.join(copyDir.path, 'blobs', blob.sha.substring(0, 2), blob.sha));
      expect(offBoxBlob.statSync().mode & 0x1FF, 0x180, reason: 'off-box blob is 0600');
      expect(Directory(p.join(backupDir.path, '.restore-test')).existsSync(), isFalse);

      final dbPath = p.join(dir.path, 'migrate', 'dearth.db');
      final migDir = Directory(p.dirname(dbPath))..createSync(recursive: true);
      final db = openHubDatabase(path: dbPath);
      await db.select(db.households).get();
      await db.close();
      raw.sqlite3.open(dbPath)
        ..execute('PRAGMA user_version = ${DearthDb.currentSchemaVersion - 1}')
        ..close();
      final snapDir = p.join(migDir.path, 'backups');
      final snapshot = snapshotBeforeMigration(dbPath, snapDir);
      expect(snapshot, isNotNull);
      expect(File(snapshot!.path).statSync().mode & 0x1FF, 0x180, reason: 'pre-migration snapshot is 0600');
      expect(Directory(snapDir).statSync().mode & 0x1FF, 0x1C0, reason: 'backup folder created 0700');
    } finally {
      await hub.stop();
    }
  });

  test('OPS-2: off-box blob copies use direct POSIX modes, not a process spawn per blob', () async {
    if (Platform.isWindows) return;
    final backupDir = Directory(p.join(dir.path, 'b'))..createSync();
    final copyDir = Directory(p.join(dir.path, 'nas'))..createSync();
    Process.runSync('chmod', ['700', backupDir.path]);
    Process.runSync('chmod', ['700', copyDir.path]);
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data'), copyDir: copyDir.path), inMemory: true);
    try {
      final now = DateTime.utc(2026, 12, 7, 10, 30);
      final backups = HubBackups(hub.db, hub.context.jobs, dir: backupDir.path, copyDir: copyDir.path, blobDir: hub.context.config.blobDir, clock: () => now);
      final blobs = <BlobEntry>[];
      for (var i = 0; i < 24; i++) {
        blobs.add(await hub.context.blobs.put(utf8.encode('private blob $i bytes'), mime: 'application/octet-stream'));
      }
      // Pre-create the target tree privately so only missing-file creation is
      // exercised (the test restore's own temp folder is the one directory
      // still made through `sh`).
      final blobsRoot = Directory(p.join(copyDir.path, 'blobs'))..createSync(recursive: true);
      for (final shard in {for (final b in blobs) b.sha.substring(0, 2)}) {
        Directory(p.join(blobsRoot.path, shard)).createSync(recursive: true);
      }
      Process.runSync('chmod', ['700', blobsRoot.path]);
      for (final shard in blobsRoot.listSync().whereType<Directory>()) {
        Process.runSync('chmod', ['700', shard.path]);
      }
      debugBackupProcessSpawns = 0;
      await backups.nightly();
      expect(debugBackupProcessSpawns, 0, reason: 'no sh/chmod process spawn per blob or folder');
      for (final b in blobs) {
        final target = File(p.join(copyDir.path, 'blobs', b.sha.substring(0, 2), b.sha));
        expect(target.readAsStringSync(), 'private blob ${blobs.indexOf(b)} bytes');
        expect(target.statSync().mode & 0x1FF, 0x180, reason: 'copied blob is 0600');
        expect(target.parent.statSync().mode & 0x1FF, 0x1C0, reason: 'target shard folder is 0700');
      }
    } finally {
      await hub.stop();
    }
  });
}
