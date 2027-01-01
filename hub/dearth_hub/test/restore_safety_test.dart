import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';

HubConfig _config(String dir, {String secretKey = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', int port = 0, String host = '127.0.0.1'}) =>
    HubConfig(dataDir: dir, secretKey: secretKey, port: port, host: host, fakeProviders: true, adminPassword: 'test-admin', jobsEnabled: false, useVips: false);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('dearth-restore-safety-test'));
  tearDown(() => dir.delete(recursive: true));

  test('OPS-2: restore refuses an idle running Hub on the same data directory until it stops', () async {
    final data = p.join(dir.path, 'data');
    final cfg = _config(data);
    final hub = await DearthHub.start(cfg, listen: false);
    final backup = await hub.context.backups.manual();
    await expectLater(
      restoreBackup(cfg, backup.path),
      throwsA(isA<StateError>().having((e) => e.message, 'message', allOf(contains('Hub'), contains('stop')))),
    );
    // Nothing was swapped while the Hub still owned the directory.
    expect(File(cfg.dbPath).existsSync(), isTrue);
    expect(File('${cfg.dbPath}.before-restore').existsSync(), isFalse);

    await hub.stop();
    final summary = await restoreBackup(cfg, backup.path);
    expect(summary['schema'], DearthDb.currentSchemaVersion);
    expect(summary['vaultDecryptable'], isTrue);
    expect(File('${cfg.dbPath}.before-restore').existsSync(), isTrue);
  });

  test('OPS-2: restore also refuses a Hub listening on the configured port in another data directory', () async {
    final source = p.join(dir.path, 'source');
    final hub = await DearthHub.start(_config(source));
    try {
      final backup = await hub.context.backups.manual();
      final target = p.join(dir.path, 'target');
      await expectLater(
        restoreBackup(_config(target, port: hub.port), backup.path),
        throwsA(isA<StateError>().having((e) => e.message, 'message', allOf(contains('listening'), contains('stop')))),
      );
      expect(File(p.join(target, 'dearth.db')).existsSync(), isFalse);
    } finally {
      await hub.stop();
    }
  });

  test('OPS-2: a failed Hub start releases its lock and database so a restart can begin', () async {
    final blocker = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => blocker.close(force: true));
    final data = p.join(dir.path, 'data');
    await expectLater(DearthHub.start(_config(data, port: blocker.port)), throwsA(isA<SocketException>()));
    final hub = await DearthHub.start(_config(data), listen: false);
    await hub.stop();
  });

  test('OPS-2: missing blobs are refused before touching the live blob store, with no temp leftovers', () async {
    final source = p.join(dir.path, 'source');
    final hub = await DearthHub.start(_config(source), listen: false);
    final kept = await hub.context.blobs.put(utf8.encode('referenced photo bytes'), mime: 'image/jpeg');
    final unrelated = await hub.context.blobs.put(utf8.encode('unrelated valid blob'), mime: 'audio/mp4');
    await hub.context.kernel.upsert('photo_items', 'p1', {'source_id': 's1', 'remote_id': 'r1', 'blob_ref': kept.sha});
    final backup = await hub.context.backups.manual();
    await hub.stop();

    final target = p.join(dir.path, 'target');
    final liveOld = File(p.join(target, 'blobs', 'ff', 'old'))..createSync(recursive: true);
    liveOld.writeAsStringSync('keep me');
    final unrelatedSource = p.join(dir.path, 'other-blobs');
    final unrelatedRel = p.join(unrelated.sha.substring(0, 2), unrelated.sha);
    final stagedSource = File(p.join(unrelatedSource, unrelatedRel))..createSync(recursive: true);
    File(p.join(source, 'blobs', unrelatedRel)).copySync(stagedSource.path);

    await expectLater(
      restoreBackup(_config(target), backup.path, blobsDir: unrelatedSource),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('missing'))),
    );
    expect(liveOld.readAsStringSync(), 'keep me');
    expect(File(p.join(target, 'blobs', unrelatedRel)).existsSync(), isFalse, reason: 'staged blobs are never installed on refusal');
    expect(Directory(target).listSync().where((e) => p.basename(e.path).startsWith('.restore-blobs-')), isEmpty);
    expect(File('${p.join(target, 'dearth.db')}.restore.part').existsSync(), isFalse);
    expect(File(p.join(target, 'dearth.db')).existsSync(), isFalse);
  });

  test('OPS-2: a blob whose content does not match its name is rejected without touching anything', () async {
    final source = p.join(dir.path, 'source');
    final hub = await DearthHub.start(_config(source), listen: false);
    final blob = await hub.context.blobs.put(utf8.encode('the real blob'), mime: 'image/jpeg');
    await hub.context.kernel.upsert('photo_items', 'p1', {'source_id': 's1', 'remote_id': 'r1', 'blob_ref': blob.sha});
    final backup = await hub.context.backups.manual();
    await hub.stop();

    final badSource = p.join(dir.path, 'bad-blobs');
    final badFile = File(p.join(badSource, blob.sha.substring(0, 2), blob.sha))..createSync(recursive: true);
    badFile.writeAsStringSync('evil blob with another hash');

    final target = p.join(dir.path, 'target');
    final old = File(p.join(target, 'blobs', 'ff', 'old'))..createSync(recursive: true);
    old.writeAsStringSync('still here');
    await expectLater(
      restoreBackup(_config(target), backup.path, blobsDir: badSource),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('does not match its content'))),
    );
    expect(old.readAsStringSync(), 'still here');
    expect(File(p.join(target, 'blobs', blob.sha.substring(0, 2), blob.sha)).existsSync(), isFalse);
    expect(Directory(target).listSync().where((e) => p.basename(e.path).startsWith('.restore-blobs-')), isEmpty);
    expect(File('${p.join(target, 'dearth.db')}.restore.part').existsSync(), isFalse);
  });

  test('OPS-2: a same-length wrong target blob is overwritten with the verified content', () async {
    final source = p.join(dir.path, 'source');
    final hub = await DearthHub.start(_config(source), listen: false);
    const good = 'good photo bytes';
    final blob = await hub.context.blobs.put(utf8.encode(good), mime: 'image/jpeg');
    await hub.context.kernel.upsert('photo_items', 'p1', {'source_id': 's1', 'remote_id': 'r1', 'blob_ref': blob.sha});
    final backup = await hub.context.backups.manual();
    await hub.stop();

    final target = p.join(dir.path, 'target');
    final targetBlob = File(p.join(target, 'blobs', blob.sha.substring(0, 2), blob.sha))..createSync(recursive: true);
    targetBlob.writeAsStringSync('bad! photo bytes'); // same length, wrong content
    expect(targetBlob.lengthSync(), good.length);

    final summary = await restoreBackup(_config(target), backup.path, blobsDir: p.join(source, 'blobs'));
    expect(summary['blobsCopied'], 1);
    expect(targetBlob.readAsStringSync(), good);
    expect(Directory(target).listSync().where((e) => p.basename(e.path).startsWith('.restore-blobs-')), isEmpty);
    expect(File('${p.join(target, 'dearth.db')}.restore.part').existsSync(), isFalse);
  });

  test('OPS-2/OPS-9: restore refuses a backup with future row/field/op-log HLCs and leaves live data untouched', () async {
    final source = p.join(dir.path, 'source');
    final sourceHub = await DearthHub.start(_config(source), listen: false);
    await sourceHub.context.kernel.upsert('notes', 'n1', {'body': 'from backup'});
    final backup = await sourceHub.context.backups.manual();
    await sourceHub.stop();

    final target = p.join(dir.path, 'target');
    final targetCfg = _config(target);
    final targetHub = await DearthHub.start(targetCfg, listen: false);
    await targetHub.context.kernel.upsert('notes', 'live', {'body': 'keep me'});
    await targetHub.stop();
    final liveBytes = File(targetCfg.dbPath).readAsBytesSync();
    final future = Hlc(DateTime.now().add(const Duration(days: 365)).millisecondsSinceEpoch, 0, 'hub').pack();

    final original = raw.sqlite3.open(backup.path, mode: raw.OpenMode.readOnly);
    late String originalClock;
    late String originalOpId;
    late String originalOpJson;
    try {
      originalClock = original.select("SELECT sync_clock FROM notes WHERE id = 'n1'").first['sync_clock'] as String;
      final op = original.select('SELECT op_id, op_json FROM op_log ORDER BY seq DESC LIMIT 1').first;
      originalOpId = op['op_id'] as String;
      originalOpJson = op['op_json'] as String;
    } finally {
      original.close();
    }

    final badRow = backup.copySync(p.join(dir.path, 'bad-row.db'));
    final badField = backup.copySync(p.join(dir.path, 'bad-field.db'));
    final badLog = backup.copySync(p.join(dir.path, 'bad-oplog.db'));
    raw.sqlite3.open(badRow.path)
      ..execute("UPDATE notes SET sync_hlc = ? WHERE id = 'n1'", [future])
      ..close();
    raw.sqlite3.open(badField.path)
      ..execute("UPDATE notes SET sync_clock = ? WHERE id = 'n1'", [jsonEncode({...decodeClock(originalClock), 'body': future})])
      ..close();
    raw.sqlite3.open(badLog.path)
      ..execute('UPDATE op_log SET op_json = ? WHERE op_id = ?', [jsonEncode({...(jsonDecode(originalOpJson) as Map<String, Object?>), 'h': future}), originalOpId])
      ..close();

    for (final bad in [badRow, badField, badLog]) {
      await expectLater(
        restoreBackup(targetCfg, bad.path),
        throwsA(isA<StateError>().having((e) => e.message, 'message', allOf(contains('clock'), contains('future')))),
        reason: p.basename(bad.path),
      );
      expect(File(targetCfg.dbPath).readAsBytesSync(), liveBytes, reason: 'live DB untouched by ${p.basename(bad.path)}');
      expect(File('${targetCfg.dbPath}.before-restore').existsSync(), isFalse);
      expect(File('${targetCfg.dbPath}.restore.part').existsSync(), isFalse);
      expect(Directory(target).listSync().where((e) => p.basename(e.path).startsWith('.restore-blobs-')), isEmpty);
    }

    // The unmodified backup still restores normally.
    final summary = await restoreBackup(targetCfg, backup.path);
    expect(summary['schema'], DearthDb.currentSchemaVersion);
    final restored = await DearthHub.start(targetCfg, listen: false);
    try {
      expect((await restored.context.kernel.store.readRow('notes', 'n1'))!['body'], 'from backup');
      expect(await restored.context.kernel.store.readRow('notes', 'live'), isNull);
    } finally {
      await restored.stop();
    }
  });

  test('SPEC §14.5/SEC-6: restore creates private DB/blobs and tightens existing before-restore copies on POSIX', () async {
    if (Platform.isWindows) return;
    final source = p.join(dir.path, 'source');
    final sourceHub = await DearthHub.start(_config(source), listen: false);
    final blob = await sourceHub.context.blobs.put(utf8.encode('restored private blob'), mime: 'image/jpeg');
    await sourceHub.context.kernel.upsert('photo_items', 'p1', {'source_id': 's1', 'remote_id': 'r1', 'blob_ref': blob.sha});
    final backup = await sourceHub.context.backups.manual();
    await sourceHub.stop();
    final sourceBlobs = p.join(source, 'blobs');

    // Restore over a live database in a permissive data folder.
    final target = p.join(dir.path, 'target');
    final targetCfg = _config(target);
    final targetHub = await DearthHub.start(targetCfg, listen: false);
    await targetHub.context.kernel.upsert('notes', 'live', {'body': 'old'});
    await targetHub.stop();
    Process.runSync('chmod', ['755', target]);
    final summary = await restoreBackup(targetCfg, backup.path, blobsDir: sourceBlobs);
    expect(summary['blobsCopied'], 1);
    expect(Directory(target).statSync().mode & 0x1FF, 0x1C0, reason: 'restored data folder is 0700');
    expect(File(targetCfg.dbPath).statSync().mode & 0x1FF, 0x180, reason: 'restored dearth.db is 0600');
    final before = File('${targetCfg.dbPath}.before-restore');
    expect(before.existsSync(), isTrue);
    expect(before.statSync().mode & 0x1FF, 0x180, reason: '.before-restore is 0600');
    for (final suffix in ['-wal', '-shm']) {
      final sidecar = File('${before.path}$suffix');
      if (sidecar.existsSync()) expect(sidecar.statSync().mode & 0x1FF, 0x180, reason: '.before-restore$suffix is 0600');
    }
    final restoredBlob = File(p.join(target, 'blobs', blob.sha.substring(0, 2), blob.sha));
    expect(restoredBlob.readAsStringSync(), 'restored private blob');
    expect(restoredBlob.statSync().mode & 0x1FF, 0x180, reason: 'restored blob is 0600');
    expect(Directory(p.join(target, 'blobs')).statSync().mode & 0x1FF, 0x1C0, reason: 'restored blob root is 0700');
    expect(restoredBlob.parent.statSync().mode & 0x1FF, 0x1C0, reason: 'restored blob shard folder is 0700');
    expect(File('${targetCfg.dbPath}.restore.part').existsSync(), isFalse);
    expect(Directory(target).listSync().where((e) => p.basename(e.path).startsWith('.restore-blobs-')), isEmpty);

    // A pre-wave-4 permissive .before-restore artifact is tightened even when
    // this restore starts from an empty data folder.
    final fresh = p.join(dir.path, 'fresh');
    final freshCfg = _config(fresh);
    Directory(fresh).createSync(recursive: true);
    Process.runSync('chmod', ['755', fresh]);
    final stale = File('${freshCfg.dbPath}.before-restore')..writeAsStringSync('old db copy');
    final staleWal = File('${freshCfg.dbPath}.before-restore-wal')..writeAsStringSync('old wal');
    Process.runSync('chmod', ['644', stale.path]);
    Process.runSync('chmod', ['644', staleWal.path]);
    await restoreBackup(freshCfg, backup.path, blobsDir: sourceBlobs);
    expect(Directory(fresh).statSync().mode & 0x1FF, 0x1C0, reason: 'permissive data folder tightened to 0700');
    expect(File(freshCfg.dbPath).statSync().mode & 0x1FF, 0x180, reason: 'fresh restored dearth.db is 0600');
    expect(stale.statSync().mode & 0x1FF, 0x180, reason: 'existing permissive .before-restore tightened to 0600');
    expect(staleWal.statSync().mode & 0x1FF, 0x180, reason: 'existing permissive .before-restore-wal tightened to 0600');
    final freshBlob = File(p.join(fresh, 'blobs', blob.sha.substring(0, 2), blob.sha));
    expect(freshBlob.readAsStringSync(), 'restored private blob');
    expect(freshBlob.statSync().mode & 0x1FF, 0x180);
    expect(freshBlob.parent.statSync().mode & 0x1FF, 0x1C0);
  });

  test('OPS-2: a failure moving -wal after the main DB move rolls back dearth.db and every sidecar', () async {
    final source = p.join(dir.path, 'source');
    final sourceHub = await DearthHub.start(_config(source), listen: false);
    await sourceHub.context.kernel.upsert('notes', 'n1', {'body': 'from backup'});
    final backup = await sourceHub.context.backups.manual();
    await sourceHub.stop();

    final target = p.join(dir.path, 'target');
    final cfg = _config(target);
    final targetHub = await DearthHub.start(cfg, listen: false);
    await targetHub.context.kernel.upsert('notes', 'live', {'body': 'keep me'});
    await targetHub.stop();
    final liveMain = File(cfg.dbPath);
    expect(liveMain.existsSync(), isTrue);
    final wal = File('${cfg.dbPath}-wal');
    final shm = File('${cfg.dbPath}-shm');
    final journal = File('${cfg.dbPath}-journal');
    // A directory where -wal's backup path should go makes the -wal rename
    // fail after the main database already moved to .before-restore.
    final blocker = Directory('${cfg.dbPath}.before-restore-wal');
    addTearDown(() async {
      if (!Platform.isWindows) Process.runSync('chmod', ['700', blocker.path]);
      try {
        blocker.deleteSync(recursive: true);
      } on Object {
        // Best effort test cleanup.
      }
    });

    await expectLater(
      restoreBackup(
        cfg,
        backup.path,
        // The live database probe opens and closes SQLite, which cleans up
        // ordinary sidecars; stage them for the swap loop itself.
        debugBeforeSwap: () {
          wal.writeAsStringSync('old wal bytes');
          shm.writeAsStringSync('old shm bytes');
          journal.writeAsStringSync('old journal bytes');
          blocker.createSync();
        },
      ),
      throwsA(isA<FileSystemException>()),
    );

    expect(liveMain.existsSync(), isTrue, reason: 'the old main database is back in place');
    expect(File('${cfg.dbPath}.before-restore').existsSync(), isFalse, reason: 'a rolled-back main is not left as a backup');
    expect(wal.existsSync(), isTrue, reason: '-wal stays with the live database');
    expect(shm.existsSync(), isTrue, reason: '-shm stays with the live database');
    expect(journal.existsSync(), isTrue, reason: '-journal stays with the live database');
    expect(wal.readAsStringSync(), 'old wal bytes');
    expect(shm.readAsStringSync(), 'old shm bytes');
    expect(journal.readAsStringSync(), 'old journal bytes');
    expect(File('${cfg.dbPath}.restore.swapping').existsSync(), isFalse, reason: 'the swap marker is cleared after rollback');
    expect(File('${cfg.dbPath}.restore.part').existsSync(), isFalse, reason: 'the staged restore database is cleaned up');
    final opened = raw.sqlite3.open(cfg.dbPath);
    try {
      expect(opened.select("SELECT body FROM notes WHERE id = 'live'").single['body'], 'keep me');
      expect(opened.select("SELECT body FROM notes WHERE id = 'n1'"), isEmpty);
    } finally {
      opened.close();
    }
  });

  test('OPS-2: restore moves an existing -journal beside .before-restore and removes orphaned sidecars', () async {
    final source = p.join(dir.path, 'source');
    final sourceHub = await DearthHub.start(_config(source), listen: false);
    await sourceHub.context.kernel.upsert('notes', 'n1', {'body': 'from backup'});
    final backup = await sourceHub.context.backups.manual();
    await sourceHub.stop();

    final target = p.join(dir.path, 'target');
    final cfg = _config(target);
    final targetHub = await DearthHub.start(cfg, listen: false);
    await targetHub.context.kernel.upsert('notes', 'live', {'body': 'old'});
    await targetHub.stop();
    final journal = File('${cfg.dbPath}-journal');
    final summary = await restoreBackup(
      cfg,
      backup.path,
      // Stage a journal that exists at swap time (SQLite's live-DB probe
      // normally removes a stale one before the swap loop runs).
      debugBeforeSwap: () => journal.writeAsStringSync('old rollback journal'),
    );
    expect(summary['schema'], DearthDb.currentSchemaVersion);
    expect(journal.existsSync(), isFalse, reason: 'our -journal is not left beside the restored database');
    final keptJournal = File('${cfg.dbPath}.before-restore-journal');
    expect(keptJournal.existsSync(), isTrue);
    expect(keptJournal.readAsStringSync(), 'old rollback journal');
    if (!Platform.isWindows) expect(keptJournal.statSync().mode & 0x1FF, 0x180, reason: '.before-restore-journal is 0600');
    final restored = await DearthHub.start(cfg, listen: false);
    try {
      expect((await restored.context.kernel.store.readRow('notes', 'n1'))!['body'], 'from backup');
    } finally {
      await restored.stop();
    }

    // With no live database, orphaned sidecars must not be left for the new
    // database to replay.
    final fresh = p.join(dir.path, 'fresh');
    final freshCfg = _config(fresh);
    Directory(fresh).createSync(recursive: true);
    final orphanJournal = File('${freshCfg.dbPath}-journal')..writeAsStringSync('orphan journal');
    final orphanWal = File('${freshCfg.dbPath}-wal')..writeAsStringSync('orphan wal');
    await restoreBackup(freshCfg, backup.path);
    expect(orphanJournal.existsSync(), isFalse);
    expect(orphanWal.existsSync(), isFalse);
    expect(File(freshCfg.dbPath).existsSync(), isTrue);
  });

  test('OPS-2: startup recovers a live DB left in .before-restore by a crash mid-swap', () async {
    final data = p.join(dir.path, 'data');
    final cfg = _config(data);
    final hub = await DearthHub.start(cfg, listen: false);
    await hub.context.kernel.upsert('notes', 'live', {'body': 'keep me'});
    await hub.stop();
    // Simulate a process that died after moving the old DB out and before
    // installing the restored one.
    final marker = File('${cfg.dbPath}.restore.swapping')..writeAsStringSync('restore-swap');
    File(cfg.dbPath).renameSync('${cfg.dbPath}.before-restore');
    expect(File(cfg.dbPath).existsSync(), isFalse);

    final restarted = await DearthHub.start(cfg, listen: false);
    try {
      expect((await restarted.context.kernel.store.readRow('notes', 'live'))!['body'], 'keep me');
    } finally {
      await restarted.stop();
    }
    expect(File(cfg.dbPath).existsSync(), isTrue);
    expect(marker.existsSync(), isFalse, reason: 'recovery clears its marker after restoring the old DB');
  });

  test('OPS-2/HUB-05: restore refuses a wrong key before swapping; explicit override reports vaultDecryptable false', () async {
    final source = p.join(dir.path, 'source');
    final hub = await DearthHub.start(_config(source, secretKey: 'a' * 64), listen: false);
    final backup = await hub.context.backups.manual();
    expect(await hub.context.vault.get('admin:password'), isNotNull);
    await hub.stop();

    final wrong = p.join(dir.path, 'wrong-key');
    final wrongCfg = _config(wrong, secretKey: 'b' * 64);
    await expectLater(
      restoreBackup(wrongCfg, backup.path),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          allOf(contains('encrypted secrets'), contains('original key'), contains('allow-unreadable-vault')),
        ),
      ),
    );
    expect(File(wrongCfg.dbPath).existsSync(), isFalse, reason: 'live database untouched by a wrong-key restore');
    expect(File('${wrongCfg.dbPath}.restore.part').existsSync(), isFalse);
    final bad = await restoreBackup(wrongCfg, backup.path, allowUnreadableVault: true);
    expect(bad['vaultDecryptable'], isFalse);
    expect(File(p.join(wrong, 'dearth.db')).existsSync(), isTrue);

    final right = p.join(dir.path, 'right-key');
    final good = await restoreBackup(_config(right, secretKey: 'a' * 64), backup.path);
    expect(good['vaultDecryptable'], isTrue);
    expect(File(p.join(right, 'dearth.db')).existsSync(), isTrue);
  });
}
