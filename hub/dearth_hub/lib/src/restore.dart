import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;

import 'config.dart';
import 'jobs/basic_jobs.dart' show referencedBlobs;

final _log = Logger('restore');

/// Restores a backup database (and optionally blobs) into a stopped Hub's
/// data directory (SPEC §8.7, OPS-2). Validates the backup, keeps the current
/// database as `<db>.before-restore`, refuses to overwrite a running Hub's
/// database, and verifies referenced blobs after copying.
Future<Map<String, Object?>> restoreBackup(
  HubConfig config,
  String backupPath, {
  String? blobsDir,
  bool allowMissingBlobs = false,
}) async {
  final backup = File(backupPath);
  if (!backup.existsSync()) throw FileSystemException('Backup not found', backupPath);
  final dbPath = config.dbPath;
  if (File(dbPath).existsSync()) {
    // Refuse if the Hub is listening on its port.
    try {
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, config.port, timeout: const Duration(milliseconds: 600));
      socket.destroy();
      throw StateError('A Hub is still listening on port ${config.port}; stop it before restoring');
    } on StateError {
      rethrow;
    } on Object {
      // Nothing listening: continue.
    }
    final live = raw.sqlite3.open(dbPath);
    try {
      live.execute('PRAGMA busy_timeout = 0');
      live.execute('BEGIN EXCLUSIVE');
      live.execute('ROLLBACK');
    } on raw.SqliteException catch (e) {
      // busy/locked (5/6) means a running Hub or another process holds it.
      // A corrupt/not-a-database file may instead be replaced by a restore.
      if (e.resultCode == 5 || e.resultCode == 6) {
        throw StateError('The Hub database is in use; stop the Hub before restoring');
      }
    } finally {
      live.close();
    }
  }

  // Validate the backup before touching anything.
  final check = raw.sqlite3.open(backup.path, mode: raw.OpenMode.readOnly);
  try {
    final verdict = check.select('PRAGMA integrity_check').map((r) => '${r.values.first}').join('; ');
    if (verdict != 'ok') throw StateError('Backup failed integrity check: $verdict');
    final version = check.userVersion;
    if (version > DearthDb.currentSchemaVersion) {
      throw StateError('Backup schema $version is newer than this Hub (${DearthDb.currentSchemaVersion}); update the Hub first');
    }
    final hasHouseholds = check.select("SELECT 1 FROM sqlite_master WHERE type='table' AND name='households'").isNotEmpty;
    if (!hasHouseholds) throw StateError('Backup has no households table; is it a Dearth database?');
  } finally {
    check.close();
  }

  final tempDb = File('$dbPath.restore.part');
  tempDb.parent.createSync(recursive: true);
  if (tempDb.existsSync()) tempDb.deleteSync();
  await backup.copy(tempDb.path);

  // Copy blobs before swapping the database so a mismatch leaves the live
  // Hub untouched. The source is --blobs-dir, or a `blobs/` folder beside an
  // off-box backup file.
  final blobSource = blobsDir ?? p.join(p.dirname(backup.path), 'blobs');
  var copiedBlobs = 0;
  if (Directory(blobSource).existsSync()) {
    final sourceRoot = Directory(blobSource);
    await for (final e in sourceRoot.list(recursive: true, followLinks: false)) {
      if (e is! File || !RegExp(r'^[a-f0-9]{64}$').hasMatch(p.basename(e.path))) continue;
      final rel = p.relative(e.path, from: blobSource);
      if (rel.split(p.separator).length != 2) continue;
      final target = File(p.join(config.blobDir, rel));
      if (target.existsSync() && target.lengthSync() == e.lengthSync()) continue;
      target.parent.createSync(recursive: true);
      await e.copy('${target.path}.part');
      File('${target.path}.part').renameSync(target.path);
      copiedBlobs++;
    }
  }

  // Verify every referenced blob exists before replacing the live database.
  final missing = <String>[];
  final restored = DearthDb(NativeDatabase(tempDb));
  try {
    final refs = await referencedBlobs(restored);
    for (final sha in refs) {
      if (!File(p.join(config.blobDir, sha.substring(0, 2), sha)).existsSync()) missing.add(sha);
    }
  } finally {
    await restored.close();
  }
  if (missing.isNotEmpty && !allowMissingBlobs) {
    tempDb.deleteSync();
    throw StateError('Backup references ${missing.length} blob(s) missing from ${config.blobDir} '
        '(copy them with --blobs-dir, or pass --allow-missing-blobs to restore the database alone)');
  }

  // Keep the current database for recovery, then swap in the restored one.
  var kept = false;
  if (File(dbPath).existsSync()) {
    final before = '$dbPath.before-restore';
    for (final suffix in ['', '-wal', '-shm']) {
      final old = File('$dbPath$suffix');
      if (!old.existsSync()) continue;
      final target = File('$before$suffix');
      if (target.existsSync()) target.deleteSync();
      old.renameSync(target.path);
    }
    kept = true;
  }
  tempDb.renameSync(dbPath);
  _log.info('Restored ${backup.path} into $dbPath ($copiedBlobs blobs copied, ${missing.length} missing)');
  return {
    'db': dbPath,
    'beforeRestore': kept ? '$dbPath.before-restore' : null,
    'blobsCopied': copiedBlobs,
    'missingBlobs': missing.length,
    'schema': _userVersion(dbPath),
  };
}

int _userVersion(String path) {
  final db = raw.sqlite3.open(path, mode: raw.OpenMode.readOnly);
  try {
    return db.userVersion;
  } finally {
    db.close();
  }
}
