import 'dart:async';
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

  test('GC post-commit move leaves the file of a paused putUpload that replaced the same sha', () async {
    final bytes = [0xFF, 0xD8, 0xFF, 0xE0, 4, 5, 6, 7];
    final headerStarted = Completer<void>();
    final headerRelease = Completer<void>();
    var blockHeader = false;
    Future<ProcessResult> run(String executable, List<String> args) async {
      if (executable == 'vips' && args.first == '--version') return ProcessResult(0, 0, 'vips', '');
      if (executable == 'vipsheader') {
        if (blockHeader) {
          blockHeader = false;
          headerStarted.complete();
          await headerRelease.future;
        }
        return ProcessResult(0, 0, 'width: 8\nheight: 8\n', '');
      }
      return ProcessResult(0, 0, '', '');
    }

    final blobs = BlobStore(db, dir.path, run: run, clock: () => now);
    final old = await blobs.put(bytes, mime: 'image/jpeg');
    now = now.add(const Duration(days: 8));
    final gcPaused = Completer<void>();
    final gcRelease = Completer<void>();
    var paused = false;
    blobs.debugBeforeTrash = (sha) async {
      if (sha == old.sha && !paused) {
        paused = true;
        gcPaused.complete();
        await gcRelease.future;
      }
    };
    final gcFuture = blobs.garbageCollect(const {}, referenceScan: () async => const <String>{});
    await gcPaused.future;
    expect(await blobs.entry(old.sha), isNull, reason: 'the old row was deleted and committed');

    // Re-upload the same sha and pause between the file rename and row insert.
    blockHeader = true;
    final uploadFuture = blobs.putUpload(Stream.value(bytes), requestedMime: 'image/jpeg');
    await headerStarted.future;
    expect(blobs.fileFor(old.sha).existsSync(), isTrue, reason: 'the new file is already renamed into place');
    expect(await blobs.entry(old.sha), isNull, reason: 'the new row is not inserted yet');

    gcRelease.complete();
    await gcFuture;
    expect(blobs.fileFor(old.sha).existsSync(), isTrue, reason: 'GC must not move a file being stored for the same sha');

    headerRelease.complete();
    final saved = await uploadFuture;
    expect(saved.sha, old.sha);
    expect(await blobs.entry(old.sha), isNotNull);
    expect(blobs.fileFor(old.sha).existsSync(), isTrue);
    expect(blobs.fileFor(old.sha).readAsBytesSync(), bytes);
  });

  test('GC post-commit move re-checks live rows created after its delete commit', () async {
    final bytes = [1, 2, 3, 4];
    final blobs = BlobStore(db, dir.path, useVips: false, clock: () => now);
    final old = await blobs.put(bytes, mime: 'audio/mp4');
    now = now.add(const Duration(days: 8));
    final gcPaused = Completer<void>();
    final gcRelease = Completer<void>();
    var paused = false;
    blobs.debugBeforeTrash = (sha) async {
      if (sha == old.sha && !paused) {
        paused = true;
        gcPaused.complete();
        await gcRelease.future;
      }
    };
    final gcFuture = blobs.garbageCollect(const {}, referenceScan: () async => const <String>{});
    await gcPaused.future;
    expect(await blobs.entry(old.sha), isNull);

    // A completed save re-creates the row and file before GC reaches its move.
    final saved = await blobs.put(bytes, mime: 'audio/mp4');
    expect(saved.sha, old.sha);
    gcRelease.complete();
    await gcFuture;
    expect(await blobs.entry(old.sha), isNotNull, reason: 'the re-created live row stays');
    expect(blobs.fileFor(old.sha).existsSync(), isTrue, reason: 'GC re-checks live rows before moving the file');
  });

  test('SEC-5: Hub MIME allowlist is the shared core set and cannot drift', () {
    expect(BlobStore.inlineMimes, kInlineBlobMimes);
    expect(BlobStore.inlineImageMimes, {...kInlineBlobMimes.where((m) => m.startsWith('image/'))});
    expect(BlobStore.inlineAudioMimes, {...kInlineBlobMimes.where((m) => m.startsWith('audio/'))});
    for (final mime in [...kInlineBlobMimes, 'text/html', 'image/svg+xml', ' IMAGE/PNG; charset=x ']) {
      expect(BlobStore.safeMime(mime), safeBlobMime(mime), reason: mime);
      expect(BlobStore.isInlineMime(mime), kInlineBlobMimes.contains(mime.toLowerCase().split(';').first.trim()), reason: mime);
    }
  });
}
