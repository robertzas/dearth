import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Blob GC vs concurrent import/restore (HUB-5/OPS-2): reference scanning and
/// row deletion are one transaction, files are moved only after commit, and a
/// newly uploaded blob is protected by the age grace period.
void main() {
  late Directory dir;
  late DearthDb db;
  late DateTime now;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-gc-race-test');
    db = DearthDb(NativeDatabase.memory());
    now = DateTime.utc(2026, 12, 27, 12);
  });

  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  Map<String, Object?> snapshotFor(String noteId, String sha) {
    final hlc = Hlc(now.millisecondsSinceEpoch, 0, 'dev').pack();
    return {
      'schema': kSchemaMajor,
      'restore': true,
      'tables': {
        'notes': [
          {'id': noteId, 'body': 'imported', 'blob_ref': sha, 'sync_hlc': hlc},
        ],
      },
    };
  }

  test('GC rescans references inside its delete transaction and keeps a blob imported after the caller snapshot', () async {
    final blobs = BlobStore(db, dir.path, useVips: false, clock: () => now);
    final kernel = HubKernel(db, wallClock: () => now.millisecondsSinceEpoch);
    final blob = await blobs.put([1, 2, 3], mime: 'image/jpeg');
    now = now.add(const Duration(days: 8));

    await kernel.importSnapshot(
      snapshotFor('n-import', blob.sha),
      restore: true,
      blobFileExists: (sha) => blobs.fileFor(sha).existsSync(),
    );

    // Even when the caller's pre-scan set is empty, the transaction rescans
    // and sees the imported row pointing at the old unused blob.
    final removed = await blobs.garbageCollect(const {}, referenceScan: () => referencedBlobs(db));
    expect(removed, 0);
    expect(await blobs.entry(blob.sha), isNotNull);
    expect(blobs.fileFor(blob.sha).existsSync(), isTrue);
  });

  test('GC keeps very recent unreferenced blobs during the grace period', () async {
    final blobs = BlobStore(db, dir.path, useVips: false, clock: () => now);
    final fresh = await blobs.put([9, 8, 7], mime: 'image/jpeg');
    expect(await blobs.garbageCollect(const {}, referenceScan: () => referencedBlobs(db)), 0);
    expect(await blobs.entry(fresh.sha), isNotNull);
    expect(blobs.fileFor(fresh.sha).existsSync(), isTrue);

    now = now.add(const Duration(days: 8));
    expect(await blobs.garbageCollect(const {}, referenceScan: () => referencedBlobs(db)), 1);
    expect(await blobs.entry(fresh.sha), isNull);
    expect(blobs.fileFor(fresh.sha).existsSync(), isFalse);
  });

  test('concurrent import and GC never leave a referenced blob without its row and file', () async {
    final blobs = BlobStore(db, dir.path, useVips: false, clock: () => now);
    final kernel = HubKernel(db, wallClock: () => now.millisecondsSinceEpoch);
    for (var i = 0; i < 8; i++) {
      final blob = await blobs.put([i, 1, 2, 3], mime: 'image/jpeg');
      now = now.add(const Duration(days: 8));
      final id = 'n-race-$i';
      final importFuture = kernel
          .importSnapshot(snapshotFor(id, blob.sha), restore: true, blobFileExists: (sha) => blobs.fileFor(sha).existsSync())
          .then((_) => true, onError: (Object _) => false);
      final gcFuture = blobs.garbageCollect(const {}, referenceScan: () => referencedBlobs(db)).then((v) => v, onError: (Object _) => 0);
      final results = await Future.wait<Object>([importFuture, gcFuture]);
      final imported = results[0] as bool;
      if (imported) {
        expect(await blobs.entry(blob.sha), isNotNull, reason: 'imported row keeps its blob row');
        expect(blobs.fileFor(blob.sha).existsSync(), isTrue, reason: 'imported row keeps its blob file');
        expect(await kernel.store.readRow('notes', id), isNotNull);
      } else {
        expect(await kernel.store.readRow('notes', id), isNull, reason: 'a refused import writes no referencing row');
      }
    }
  });
}
