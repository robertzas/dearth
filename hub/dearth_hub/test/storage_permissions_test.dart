import 'dart:io';

import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  test('SEC-6/SPEC §14.5: POSIX Hub data dir, SQLite DB and WAL/SHM sidecars are private', () async {
    if (Platform.isWindows) return;
    final root = await Directory.systemTemp.createTemp('dearth-storage-perms');
    addTearDown(() => root.delete(recursive: true));

    // Fresh database in a directory that does not exist yet.
    final freshDir = Directory(p.join(root.path, 'fresh'));
    final freshPath = p.join(freshDir.path, 'dearth.db');
    final fresh = openHubDatabase(path: freshPath);
    try {
      await fresh.customSelect('SELECT 1').get();
      await fresh.kvSet('perm.probe', '1');
      expect(freshDir.statSync().mode & 0x1FF, 0x1C0, reason: 'created data directory is 0700');
      expect(File(freshPath).statSync().mode & 0x1FF, 0x180, reason: 'new dearth.db is 0600');
      for (final suffix in ['-wal', '-shm']) {
        final sidecar = File('$freshPath$suffix');
        expect(sidecar.existsSync(), isTrue, reason: 'dearth.db$suffix exists while the WAL database is open');
        expect(sidecar.statSync().mode & 0x1FF, 0x180, reason: 'dearth.db$suffix is 0600');
      }
    } finally {
      await fresh.close();
    }

    // Previously permissive directory, DB and sidecars are tightened on open.
    final oldDir = Directory(p.join(root.path, 'old'))..createSync();
    final oldPath = p.join(oldDir.path, 'dearth.db');
    final oldFile = File(oldPath)..writeAsStringSync('');
    expect(Process.runSync('chmod', ['755', oldDir.path]).exitCode, 0);
    expect(Process.runSync('chmod', ['644', oldFile.path]).exitCode, 0);
    expect(oldDir.statSync().mode & 0x1FF, isNot(0x1C0));
    expect(oldFile.statSync().mode & 0x1FF, isNot(0x180));
    final old = openHubDatabase(path: oldPath);
    try {
      await old.customSelect('SELECT 1').get();
      await old.kvSet('perm.probe', '1');
      expect(oldDir.statSync().mode & 0x1FF, 0x1C0, reason: 'existing data directory is tightened to 0700');
      expect(oldFile.statSync().mode & 0x1FF, 0x180, reason: 'existing dearth.db is tightened to 0600');
      for (final suffix in ['-wal', '-shm']) {
        final sidecar = File('$oldPath$suffix');
        expect(sidecar.existsSync(), isTrue, reason: 'dearth.db$suffix exists while the WAL database is open');
        expect(sidecar.statSync().mode & 0x1FF, 0x180, reason: 'existing dearth.db$suffix is tightened to 0600');
      }
    } finally {
      await old.close();
    }
  });
}
