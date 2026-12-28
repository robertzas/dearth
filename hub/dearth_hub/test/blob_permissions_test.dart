import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// POSIX permissions for the Hub blob store: originals, upload temps,
/// variants and trash are created private (0600 files / 0700 folders) from the
/// first moment they exist, and existing permissive files are tightened.
void main() {
  late Directory dir;
  late DearthDb db;
  late DateTime now;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-blob-perms-test');
    db = DearthDb(NativeDatabase.memory());
    now = DateTime.utc(2026, 12, 27, 12);
  });

  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  Future<ProcessResult> fakeTool(String executable, List<String> args) async {
    if (args.first == '--version') return ProcessResult(0, 0, 'vips', '');
    if (executable == 'vipsheader') return ProcessResult(0, 0, 'width: 8\nheight: 8\n', '');
    if (executable == 'vips') {
      final out = args[2].split('[').first;
      await File(out).writeAsBytes([0xFF, 0xD8, 0xFF, 0xD9]);
      return ProcessResult(0, 0, '', '');
    }
    return ProcessResult(0, 0, '', '');
  }

  test('SEC-5: blob files, temp dir, variants and trash are 0600/0700 and existing files are tightened', () async {
    if (Platform.isWindows) return;
    final root = Directory(dir.path);
    Process.runSync('chmod', ['755', root.path]);
    final shard = Directory('${root.path}/aa')..createSync();
    Process.runSync('chmod', ['755', shard.path]);
    final old = File('${shard.path}/old')..writeAsStringSync('old');
    Process.runSync('chmod', ['644', old.path]);

    final blobs = BlobStore(db, root.path, run: fakeTool, clock: () => now);
    expect(root.statSync().mode & 0x1FF, 0x1C0, reason: 'blob root is 0700');
    expect(shard.statSync().mode & 0x1FF, 0x1C0, reason: 'existing shard is tightened to 0700');
    expect(old.statSync().mode & 0x1FF, 0x180, reason: 'existing blob file is tightened to 0600');

    final bytes = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4];
    final blob = await blobs.put(bytes, mime: 'image/jpeg');
    final blobFile = blobs.fileFor(blob.sha);
    expect(blobFile.parent.statSync().mode & 0x1FF, 0x1C0);
    expect(blobFile.statSync().mode & 0x1FF, 0x180, reason: 'stored blob is 0600');

    final upload = await blobs.putUpload(Stream.value(bytes), requestedMime: 'image/jpeg', normalize: true);
    expect(blobs.fileFor(upload.sha).statSync().mode & 0x1FF, 0x180);
    final tmp = Directory('${root.path}/.tmp');
    expect(tmp.statSync().mode & 0x1FF, 0x1C0, reason: 'upload temp directory is 0700');

    final variant = await blobs.variant(blob.sha, width: 64);
    expect(variant, isNotNull);
    expect(variant!.path, isNot(blobFile.path), reason: 'a vips variant was made');
    expect(Directory('${root.path}/v').statSync().mode & 0x1FF, 0x1C0);
    expect(variant.statSync().mode & 0x1FF, 0x180, reason: 'variant is 0600');

    now = now.add(const Duration(days: 8));
    expect(await blobs.garbageCollect(const {}), greaterThan(0));
    final trash = Directory('${root.path}/.trash');
    expect(trash.existsSync(), isTrue);
    final trashDirs = trash.listSync().whereType<Directory>().toList();
    expect(trashDirs, isNotEmpty);
    for (final d in trashDirs) {
      expect(d.statSync().mode & 0x1FF, 0x1C0, reason: 'trash folder is 0700');
      final files = d.listSync().whereType<File>().toList();
      expect(files, isNotEmpty);
      for (final f in files) {
        expect(f.statSync().mode & 0x1FF, 0x180, reason: 'trashed file is 0600');
      }
    }
  });
}
