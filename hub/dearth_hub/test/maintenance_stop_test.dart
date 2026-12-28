import 'dart:convert';
import 'dart:io';

import 'package:dearth_hub/dearth_hub.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('HUB-2: a stop during blob GC rolls the delete transaction back and leaves blobs retryable', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-gc-stop-test');
    addTearDown(() => dir.delete(recursive: true));
    final db = openHubDatabase(path: '', inMemory: true);
    addTearDown(db.close);
    var now = DateTime.utc(2026, 1, 1, 12);
    final blobs = BlobStore(db, p.join(dir.path, 'blobs'), useVips: false, clock: () => now);
    final blob = await blobs.put(utf8.encode('old blob bytes'), mime: 'application/octet-stream');
    final file = blobs.fileFor(blob.sha);
    expect(file.existsSync(), isTrue);
    now = now.add(const Duration(days: 8));

    var stop = false;
    final removed = await blobs.garbageCollect(
      const {},
      referenceScan: () async {
        stop = true;
        return const <String>{};
      },
      shouldStop: () => stop,
    );
    expect(removed, 0, reason: 'stopping in the scan rolls back instead of deleting');
    expect(await blobs.entry(blob.sha), isNotNull, reason: 'blob row remains for the retry');
    expect(file.existsSync(), isTrue, reason: 'blob file remains for the retry');

    final retry = await blobs.garbageCollect(const {}, referenceScan: () async => const <String>{});
    expect(retry, 1, reason: 'the next maintenance pass removes it normally');
    expect(await blobs.entry(blob.sha), isNull);
    expect(file.existsSync(), isFalse);
  });

  test('HUB-12: maintenance compacts old op-log rows across multiple batches and keeps recent ops', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-compact-stop-test');
    addTearDown(() => dir.delete(recursive: true));
    final db = openHubDatabase(path: '', inMemory: true);
    addTearDown(db.close);
    final kernel = HubKernel(db);
    final oldMs = DateTime.now().subtract(const Duration(days: 60)).millisecondsSinceEpoch;
    await db.batch((b) {
      for (var i = 0; i < 1200; i++) {
        b.customStatement(
          'INSERT INTO op_log (op_id, tbl, row_id, op_json, device_id, received_ms) VALUES (?, ?, ?, ?, ?, ?)',
          ['old-$i', 'notes', 'n$i', '{}', 'seed', oldMs],
        );
      }
    });
    await kernel.upsert('notes', 'recent', {'body': 'keep'});
    final backupDir = p.join(dir.path, 'backups');
    Directory(backupDir).createSync(recursive: true);
    final now = DateTime.now().toUtc();
    File(p.join(backupDir, BackupFile.nameFor('nightly', now))).writeAsStringSync('fresh marker');
    final jobs = JobStore(db);
    final backups = HubBackups(db, jobs, dir: backupDir, blobDir: p.join(dir.path, 'blobs'), clock: () => now);
    expect(backups.due, isFalse);
    final job = MaintenanceJob(kernel, BlobStore(db, p.join(dir.path, 'blobs'), useVips: false), backups, clock: () => now);
    await job.run();
    final oldCount = (await db.customSelect("SELECT COUNT(*) AS n FROM op_log WHERE op_id LIKE 'old-%'").getSingle()).read<int>('n');
    expect(oldCount, 0, reason: 'all 1200 old ops removed across batches');
    final recent = await db.customSelect("SELECT COUNT(*) AS n FROM op_log WHERE op_id NOT LIKE 'old-%'").getSingle();
    expect(recent.read<int>('n'), greaterThanOrEqualTo(1), reason: 'recent ops retained');
  });
}
