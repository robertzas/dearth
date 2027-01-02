import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/src/backups.dart';
import 'package:dearth_hub/src/blobs.dart';
import 'package:dearth_hub/src/jobs/basic_jobs.dart';
import 'package:dearth_hub/src/jobs/google_outbox.dart';
import 'package:dearth_hub/src/kernel.dart';
import 'package:dearth_hub/src/storage.dart';
import 'package:drift/drift.dart' show Value;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _FlakyStore extends JobStore {
  _FlakyStore(super.db);
  bool failNext = false;
  int writes = 0;

  @override
  Future<void> write(String id, {Map<String, Object?>? data, int? lastRunMs, int? lastOkMs, String? lastError, bool clearError = false}) async {
    if (failNext) {
      failNext = false;
      throw StateError('disk full');
    }
    writes++;
    return super.write(id, data: data, lastRunMs: lastRunMs, lastOkMs: lastOkMs, lastError: lastError, clearError: clearError);
  }
}

void main() {
  test('HUB-11: a failed outbox save keeps the dirty flag and cursor so the next save retries', () async {
    final db = openHubDatabase(path: '', inMemory: true);
    addTearDown(db.close);
    final kernel = HubKernel(db);
    final store = _FlakyStore(db);
    final outbox = GoogleOutbox(kernel, store);
    await kernel.upsert('events', 'e1', {'title': 'Dentist', 'source_id': 'cal-family'});
    await outbox.collect();
    expect(outbox.waiting, contains('e1'));
    store.failNext = true;
    await expectLater(outbox.save(), throwsA(isA<StateError>()));
    // Another save without collecting again must still persist the cursor/edit.
    await outbox.save();
    final saved = await store.data(GoogleOutbox.stateId);
    expect(saved['cursor'], greaterThan(0));
    expect((saved['waiting']! as Map).containsKey('e1'), isTrue);
  });

  test('HUB-12: maintenance still cleans up when a backup is not due', () async {
    final dir = await Directory.systemTemp.createTemp('maint-test');
    addTearDown(() => dir.delete(recursive: true));
    final db = openHubDatabase(path: '', inMemory: true);
    addTearDown(db.close);
    final kernel = HubKernel(db);
    await kernel.upsert('notes', 'n1', {'body': 'old'});
    await db.customStatement('UPDATE op_log SET received_ms = ?', [DateTime.now().subtract(const Duration(days: 60)).millisecondsSinceEpoch]);
    await db.into(db.pairings).insert(PairingsCompanion.insert(id: 'p1', code: 'ABC123', status: const Value('pending'), requestedMs: 0, expiresMs: 0));
    final backupDir = p.join(dir.path, 'backups');
    Directory(backupDir).createSync(recursive: true);
    final now = DateTime.now().toUtc();
    File(p.join(backupDir, BackupFile.nameFor('nightly', now))).writeAsStringSync('fresh marker');
    final jobs = JobStore(db);
    final backups = HubBackups(db, jobs, dir: backupDir, blobDir: p.join(dir.path, 'blobs'), clock: () => now);
    expect(backups.due, isFalse);
    final job = MaintenanceJob(kernel, BlobStore(db, p.join(dir.path, 'blobs'), useVips: false), backups, clock: () => now);
    await job.run();
    expect(await kernel.minSeq(), 0, reason: 'old op compacted');
    expect(await db.select(db.pairings).get(), isEmpty, reason: 'expired pairing removed');
  });
}
