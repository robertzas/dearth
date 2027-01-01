import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

HubConfig _config(String dir, {String? copyDir}) => HubConfig(
      dataDir: dir,
      secretKey: 'a' * 64,
      port: 0,
      host: '127.0.0.1',
      fakeProviders: true,
      adminPassword: 'test-admin',
      jobsEnabled: false,
      backupCopyDir: copyDir,
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('dearth-backup-copy-verify-test'));
  tearDown(() => dir.delete(recursive: true));

  test('OPS-2: off-box copy skips unchanged blobs, repairs changed corrupt targets, and full-scrubs weekly', () async {
    final copy = Directory(p.join(dir.path, 'nas'))..createSync();
    final hub = await DearthHub.start(_config(p.join(dir.path, 'data'), copyDir: copy.path), inMemory: true);
    try {
      final backupDir = p.join(dir.path, 'b');
      var now = DateTime.utc(2026, 12, 7, 10, 30);
      final backups = HubBackups(
        hub.db,
        hub.context.jobs,
        dir: backupDir,
        copyDir: copy.path,
        blobDir: hub.context.config.blobDir,
        clock: () => now,
      );
      final a = await hub.context.blobs.put(utf8.encode('blob a original bytes'), mime: 'application/octet-stream');
      final b = await hub.context.blobs.put(utf8.encode('blob b original bytes'), mime: 'application/octet-stream');
      File targetFor(BlobEntry e) => File(p.join(copy.path, 'blobs', e.sha.substring(0, 2), e.sha));
      final targetA = targetFor(a);
      final targetB = targetFor(b);

      await backups.nightly();
      expect(targetA.readAsStringSync(), 'blob a original bytes');
      expect(targetB.readAsStringSync(), 'blob b original bytes');

      // Corrupt A but preserve its size and mtime: the incremental check trusts
      // the manifest metadata and does not re-read it.
      const corruptA = 'Xlob a original bytes';
      final aMtime = targetA.statSync().modified;
      targetA.writeAsStringSync(corruptA);
      targetA.setLastModifiedSync(aMtime);
      // Corrupt B with a changed mtime: it is hashed and repaired.
      const corruptB = 'Xlob b original bytes';
      targetB.writeAsStringSync(corruptB);

      now = now.add(const Duration(hours: 21));
      await backups.nightly();
      expect(targetA.readAsStringSync(), corruptA, reason: 'unchanged metadata is skipped on the incremental run');
      expect(targetB.readAsStringSync(), 'blob b original bytes', reason: 'a same-length corrupt target with changed metadata is repaired');
      expect((await backups.status())['copy']! as Map<String, Object?>, containsPair('blobsAdded', 1));

      // The periodic full scrub re-hashes everything and heals even a target
      // corrupted with its size and mtime preserved.
      now = now.add(const Duration(days: 8));
      await backups.nightly();
      expect(targetA.readAsStringSync(), 'blob a original bytes', reason: 'the weekly full scrub repairs A');
      expect(targetB.readAsStringSync(), 'blob b original bytes');
      expect((await backups.status())['copy']! as Map<String, Object?>, containsPair('blobsAdded', 1));
    } finally {
      await hub.stop();
    }
  });
}
