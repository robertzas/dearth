import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;

import 'config.dart';
import 'jobs/basic_jobs.dart' show referencedBlobs;
import 'posix_perm.dart';
import 'storage.dart';

final _log = Logger('restore');

final bool _isPosix = !Platform.isWindows;

/// Sets [mode] through libc directly, with a `chmod` fallback.
bool _setMode(String path, int mode) {
  if (!_isPosix) return true;
  if (setPosixMode(path, mode)) return true;
  try {
    return Process.runSync('chmod', [mode.toRadixString(8).padLeft(3, '0'), path]).exitCode == 0;
  } on Object {
    return false;
  }
}

void _ensureMode(String path, int mode) {
  if (!_isPosix) return;
  try {
    if ((FileStat.statSync(path).mode & 0x1FF) == mode) return;
  } on Object {
    return;
  }
  _setMode(path, mode);
}

/// Creates [dir] (and missing parents) at 0700 from the instant it exists on
/// POSIX and tightens an existing permissive folder.
void _preparePrivateDir(Directory dir) {
  if (!_isPosix) {
    dir.createSync(recursive: true);
    return;
  }
  if (dir.existsSync()) {
    _ensureMode(dir.path, 0x1C0);
    return;
  }
  // A new child of an already-private parent is protected by that parent:
  // create it directly and set its mode without spawning a shell (the
  // off-box blob tree makes shard folders per prefix).
  try {
    if (dir.parent.existsSync() && (dir.parent.statSync().mode & 0x1FF) == 0x1C0) {
      dir.createSync();
      _ensureMode(dir.path, 0x1C0);
      return;
    }
  } on FileSystemException {
    // Fall through to the private-umask shell creation.
  }
  final r = Process.runSync('sh', ['-c', r'umask 077 && mkdir -p -- "$1"', 'dearth-private-dir', dir.path]);
  if (r.exitCode != 0) throw FileSystemException('Could not create a private directory', dir.path);
  _ensureMode(dir.path, 0x1C0);
}

/// Creates [file] empty at 0600 from the first moment it exists on POSIX.
void _createPrivateFile(File file) {
  if (file.existsSync()) file.deleteSync();
  if (!_isPosix) {
    file.createSync(exclusive: true);
    return;
  }
  if (createPrivateFile(file.path)) return;
  final r = Process.runSync('sh', ['-c', r'umask 077 && set -C && : > "$1"', 'dearth-private-file', file.path]);
  if (r.exitCode != 0) throw FileSystemException('Could not create a private file', file.path);
  _setMode(file.path, 0x180);
}

/// Sidecars that must move with the live database during a restore. The
/// rollback journal (`-journal`) is included so an old journal can never be
/// replayed over the newly restored database.
const List<String> _dbFileSuffixes = ['', '-wal', '-shm', '-journal'];

void _tightenExistingBeforeRestore(String before) {
  for (final suffix in _dbFileSuffixes) {
    _ensureMode('$before$suffix', 0x180);
  }
}

/// Advisory lock file a running Hub holds in its data directory (OPS-2).
/// The restore CLI and a second Hub acquire the same lock non-blocking and
/// refuse while it is held. The OS lock covers separate processes; [_held]
/// also covers two starts in the same process (POSIX `fcntl` locks are
/// per-process, so a second open would otherwise succeed).
final class HubLock {
  HubLock._(this.path, this._handle);

  final String path;
  final RandomAccessFile _handle;
  bool _released = false;
  static final Set<String> _held = {};

  static String pathFor(HubConfig config) => p.normalize(p.join(p.normalize(p.absolute(config.dataDir)), 'dearth.lock'));

  static Future<HubLock> acquire(HubConfig config) async {
    final lockPath = pathFor(config);
    if (_held.contains(lockPath)) throw StateError(_busyMessage(lockPath));
    _held.add(lockPath);
    RandomAccessFile? handle;
    try {
      _preparePrivateDir(Directory(p.dirname(lockPath)));
      final file = File(lockPath);
      if (!file.existsSync()) file.createSync();
      handle = await file.open(mode: FileMode.append);
      await handle.lock();
    } on Object {
      _held.remove(lockPath);
      try {
        await handle?.close();
      } on Object {
        // Best effort: the lock was not taken.
      }
      throw StateError(_busyMessage(lockPath));
    }
    try {
      await handle.setPosition(0);
      await handle.truncate(0);
      await handle.writeString('pid=$pid\n');
      await handle.flush();
    } on Object {
      // Diagnostic contents are optional; the lock itself is what matters.
    }
    return HubLock._(lockPath, handle);
  }

  static String _busyMessage(String path) {
    var detail = '';
    try {
      final text = File(path).readAsStringSync().trim();
      if (text.isNotEmpty) detail = ' ($text)';
    } on Object {
      // No holder details available.
    }
    return 'A Hub is using this data directory$detail; stop it before restoring or starting another Hub';
  }

  Future<void> release() async {
    if (_released) return;
    _released = true;
    try {
      await _handle.unlock();
    } on Object {
      // Closing the handle releases the lock too.
    }
    try {
      await _handle.close();
    } on Object {
      // Already closed.
    }
    _held.remove(path);
  }
}

final _blobName = RegExp(r'^[a-f0-9]{64}$');

/// Restores a backup database (and optionally blobs) into a stopped Hub's
/// data directory (SPEC §8.7, OPS-2). Validates the backup, keeps the current
/// database as `<db>.before-restore`, refuses to touch a running Hub's data
/// directory, stages and hash-checks blobs before touching the live blob
/// store, and reports whether the restored secrets decrypt with this key.
Future<Map<String, Object?>> restoreBackup(
  HubConfig config,
  String backupPath, {
  String? blobsDir,
  bool allowMissingBlobs = false,
  bool allowUnreadableVault = false,
  int Function()? wallClock,
  void Function()? debugBeforeSwap,
}) async {
  final backup = File(backupPath);
  if (!backup.existsSync()) throw FileSystemException('Backup not found', backupPath);
  final lock = await HubLock.acquire(config);
  final dbPath = config.dbPath;
  final tempDb = File('$dbPath.restore.part');
  final stageDir = Directory(p.join(config.dataDir, '.restore-blobs-${DateTime.now().microsecondsSinceEpoch}-$pid'));
  var committed = false;
  try {
    await _refuseIfHubListening(config);
    // Finish or undo a swap interrupted by an earlier crash before reading
    // the live database or preparing another restore.
    recoverInterruptedRestore(dbPath);
    if (File(dbPath).existsSync()) {
      final live = raw.sqlite3.open(dbPath);
      try {
        live.execute('PRAGMA busy_timeout = 0');
        live.execute('BEGIN EXCLUSIVE');
        live.execute('ROLLBACK');
      } on raw.SqliteException catch (e) {
        // busy/locked (5/6) means another process holds it. A corrupt/not-a-
        // database file may instead be replaced by a restore.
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
      // Reject future HLCs before copying or touching the live DB/blobs: a
      // backup from a bad clock would poison HlcClock.resume on next start.
      _validateBackupClocks(check, wallNowMs: wallClock?.call() ?? DateTime.now().millisecondsSinceEpoch);
    } finally {
      check.close();
    }

    // Restored artifacts are private from creation (SEC-6/SPEC §14.5): the
    // data directory and staging folders 0700, files 0600.
    _preparePrivateDir(Directory(config.dataDir));
    _tightenExistingBeforeRestore('$dbPath.before-restore');
    _preparePrivateDir(tempDb.parent);
    _deleteFileAndSidecars(tempDb);
    _createPrivateFile(tempDb);
    await backup.copy(tempDb.path);
    _ensureMode(tempDb.path, 0x180);

    // Stage blobs in a temp directory first: verify every file's content hash
    // matches its name and that every referenced blob exists before the live
    // blob store or database is touched.
    final staged = <String, File>{};
    final blobSource = blobsDir ?? p.join(p.dirname(backup.path), 'blobs');
    if (Directory(blobSource).existsSync()) {
      _preparePrivateDir(stageDir);
      final sourceRoot = Directory(blobSource);
      await for (final e in sourceRoot.list(recursive: true, followLinks: false)) {
        if (e is! File || !_blobName.hasMatch(p.basename(e.path))) continue;
        final rel = p.relative(e.path, from: blobSource);
        if (rel.split(p.separator).length != 2) continue;
        final sha = p.basename(e.path);
        final digest = await _sha256File(e);
        if (digest != sha) {
          throw StateError('Blob $sha does not match its content hash (`$digest`)');
        }
        final stagedFile = File(p.join(stageDir.path, sha.substring(0, 2), sha));
        if (stagedFile.existsSync()) continue;
        _preparePrivateDir(stagedFile.parent);
        _createPrivateFile(stagedFile);
        await e.copy(stagedFile.path);
        _ensureMode(stagedFile.path, 0x180);
        staged[sha] = stagedFile;
      }
    }

    // Open the staged database to find every referenced blob and check the
    // vault key before replacing the live database.
    final missing = <String>[];
    bool vaultDecryptable;
    final restored = DearthDb(NativeDatabase(tempDb));
    try {
      final refs = await referencedBlobs(restored);
      for (final sha in refs) {
        if (staged.containsKey(sha)) continue;
        final liveFile = File(p.join(config.blobDir, sha.substring(0, 2), sha));
        if (!liveFile.existsSync()) {
          missing.add(sha);
          continue;
        }
        if (await _sha256File(liveFile) != sha) missing.add(sha);
      }
      vaultDecryptable = await _canDecryptVault(restored, config.secretKey, generated: config.secretKeyGenerated);
      // Flush any WAL pages the verification may have created before rename.
      try {
        await restored.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
      } on Object {
        // Not a WAL database, or read-only: no sidecar to flush.
      }
    } finally {
      await restored.close();
    }
    if (!vaultDecryptable && !allowUnreadableVault) {
      // Fail closed before replacing the live database: a wrong key would
      // otherwise restore a Hub whose admin password and integration secrets
      // cannot be read, and startup now refuses that database anyway (HUB-05).
      throw StateError(
        'The backup\'s encrypted secrets cannot be decrypted with this secret key. '
        'Restore with the backup Hub\'s original key (--secret-key-file or DEARTH_SECRET_KEY), '
        'or pass --allow-unreadable-vault to restore anyway.',
      );
    }
    if (missing.isNotEmpty && !allowMissingBlobs) {
      throw StateError('Backup references ${missing.length} blob(s) missing from ${config.blobDir} '
          '(copy them with --blobs-dir, or pass --allow-missing-blobs to restore the database alone)');
    }
    _deleteSidecars(tempDb);

    // Install staged blobs only now, verifying the target's content hash
    // rather than trusting its length (a same-size wrong file must be fixed).
    var copiedBlobs = 0;
    if (staged.isNotEmpty) _preparePrivateDir(Directory(config.blobDir));
    for (final MapEntry(key: sha, value: stagedFile) in staged.entries) {
      final target = File(p.join(config.blobDir, sha.substring(0, 2), sha));
      _preparePrivateDir(target.parent);
      if (target.existsSync()) {
        _ensureMode(target.path, 0x180);
        if (await _sha256File(target) == sha) continue;
      }
      final part = File('${target.path}.part.$pid.${DateTime.now().microsecondsSinceEpoch}');
      try {
        _createPrivateFile(part);
        await stagedFile.copy(part.path);
        _ensureMode(part.path, 0x180);
        if (await _sha256File(part) != sha) throw StateError('Blob $sha changed while being restored');
        try {
          part.renameSync(target.path);
        } on FileSystemException {
          // Windows will not rename over an existing file; POSIX replaces it
          // atomically, which is the normal path.
          if (target.existsSync()) target.deleteSync();
          part.renameSync(target.path);
        }
        _ensureMode(target.path, 0x180);
        copiedBlobs++;
      } on Object {
        if (part.existsSync()) part.deleteSync();
        rethrow;
      }
    }

    // Keep the current database for recovery, then swap in the restored one.
    // Every move and the final rename are in one rollback scope: a failure
    // partway must never leave the data directory without dearth.db. The
    // marker lets the next start recover if the process dies mid-swap.
    debugBeforeSwap?.call();
    var kept = false;
    var installed = false;
    final moved = <String>[];
    final marker = File(restoreSwapMarkerPath(dbPath));
    final before = '$dbPath.before-restore';
    try {
      if (File(dbPath).existsSync()) {
        // Clear any old backup paths first so crash recovery only sees files
        // this swap moved.
        for (final suffix in _dbFileSuffixes) {
          final stale = File('$before$suffix');
          if (stale.existsSync()) stale.deleteSync();
        }
        _createPrivateFile(marker);
        for (final suffix in _dbFileSuffixes) {
          final old = File('$dbPath$suffix');
          if (!old.existsSync()) continue;
          final target = File('$before$suffix');
          // Tighten before the rename so the kept copy never exists permissive.
          _ensureMode(old.path, 0x180);
          old.renameSync(target.path);
          moved.add(suffix);
          _ensureMode(target.path, 0x180);
        }
        kept = true;
      } else {
        // A sidecar without a database would be replayed over the new one.
        _deleteSidecars(File(dbPath));
      }
      tempDb.renameSync(dbPath);
      _ensureMode(dbPath, 0x180);
      installed = true;
    } on Object {
      if (!installed) {
        // Put the old database and every sidecar moved so far back. Keep the
        // marker if any rollback rename failed so startup retries recovery.
        var rolledBack = true;
        for (final suffix in moved.reversed) {
          final target = File('$before$suffix');
          if (!target.existsSync()) continue;
          final live = File('$dbPath$suffix');
          try {
            if (live.existsSync()) live.deleteSync();
            target.renameSync(live.path);
            _ensureMode(live.path, 0x180);
          } on Object catch (e) {
            rolledBack = false;
            _log.severe('Could not roll back $dbPath$suffix after a failed restore: $e');
          }
        }
        if (rolledBack && marker.existsSync()) {
          try {
            marker.deleteSync();
          } on Object catch (e) {
            _log.warning('Could not remove restore marker ${marker.path}: $e');
          }
        }
      }
      rethrow;
    }
    if (marker.existsSync()) {
      try {
        marker.deleteSync();
      } on Object catch (e) {
        // The live database is already the restored one; startup recovery
        // sees both databases and keeps it, only removing this marker.
        _log.warning('Could not remove restore marker ${marker.path}: $e');
      }
    }
    committed = true;
    _log.info('Restored ${backup.path} into $dbPath ($copiedBlobs blobs copied, ${missing.length} missing)');
    return {
      'db': dbPath,
      'beforeRestore': kept ? '$dbPath.before-restore' : null,
      'blobsCopied': copiedBlobs,
      'missingBlobs': missing.length,
      'schema': _userVersion(dbPath),
      'vaultDecryptable': vaultDecryptable,
    };
  } finally {
    if (!committed) _deleteFileAndSidecars(tempDb);
    if (stageDir.existsSync()) {
      try {
        stageDir.deleteSync(recursive: true);
      } on Object {
        _log.warning('Could not remove restore staging folder ${stageDir.path}');
      }
    }
    await lock.release();
  }
}

/// Rejects any synced row field/row clock or op-log HLC more than the Hub's
/// allowed clock drift ahead of [wallNowMs] (OPS-9). Restoring such a backup
/// would let `HlcClock.resume(newestStamp())` jump the Hub clock into the
/// future, so the live database and blobs must stay untouched.
void _validateBackupClocks(raw.Database db, {required int wallNowMs}) {
  final clock = HlcClock('restore');
  final limit = wallNowMs + clock.maxDriftMs;
  void check(Object? packed, String where) {
    if (packed is! String || packed.isEmpty) return;
    final h = Hlc.tryParse(packed);
    if (h != null && h.millis > limit) {
      throw StateError('Backup has a clock in the future in $where (${h.pack()} is ${h.millis - limit} ms ahead)');
    }
  }

  final tables = {
    for (final row in db.select("SELECT name FROM sqlite_master WHERE type = 'table'"))
      if (row['name'] is String) row['name'] as String,
  };
  for (final table in kSyncTables.keys) {
    if (!tables.contains(table)) continue;
    final cols = {for (final row in db.select('PRAGMA table_info("$table")')) if (row['name'] is String) row['name'] as String};
    final hlcCol = cols.contains('sync_hlc') ? 'sync_hlc' : (cols.contains('row_hlc') ? 'row_hlc' : null);
    final hasField = cols.contains('sync_clock');
    if (hlcCol == null && !hasField) continue;
    final idExpr = cols.contains('id') ? '"id"' : 'rowid';
    final selected = [if (hlcCol != null) '"$hlcCol" AS "__hlc"', if (hasField) '"sync_clock"', '$idExpr AS "__row_id"'].join(', ');
    for (final row in db.select('SELECT $selected FROM "$table"')) {
      final id = row['__row_id'];
      if (hlcCol != null) check(row['__hlc'], '$table row $id');
      if (hasField && row['sync_clock'] is String) {
        for (final entry in decodeClock(row['sync_clock'] as String).entries) {
          check(entry.value, '$table row $id field ${entry.key}');
        }
      }
    }
  }
  if (tables.contains('op_log')) {
    final cols = {for (final row in db.select('PRAGMA table_info("op_log")')) if (row['name'] is String) row['name'] as String};
    if (cols.contains('op_json')) {
      final opIdSelect = cols.contains('op_id') ? '"op_id" AS "__op_id", ' : '';
      for (final row in db.select('SELECT $opIdSelect"op_json" FROM "op_log"')) {
        final rawJson = row['op_json'];
        final opId = cols.contains('op_id') ? row['__op_id'] : '?';
        if (rawJson is! String) throw StateError('Backup has a malformed op_log entry $opId');
        final Object? decoded;
        try {
          decoded = jsonDecode(rawJson);
        } on FormatException {
          throw StateError('Backup has a malformed op_log entry $opId');
        }
        if (decoded is! Map) throw StateError('Backup has a malformed op_log entry $opId');
        final Map<String, Object?> opJson;
        try {
          opJson = Map<String, Object?>.from(decoded);
          Op.fromJson(opJson);
        } on Object catch (e) {
          throw StateError('Backup has a malformed op_log entry $opId: $e');
        }
        if (opJson['h'] is String) check(opJson['h'], 'op_log $opId');
      }
    }
  }
}

/// Refuses when something is listening on any address the Hub may bind
/// (configured host, its resolved addresses, and loopback). The lock check is
/// primary; this also catches an older Hub process without the advisory lock.
Future<void> _refuseIfHubListening(HubConfig config) async {
  if (config.port <= 0) return;
  final addresses = <InternetAddress>[];
  void add(InternetAddress a) {
    if (!addresses.any((x) => x.address == a.address && x.type == a.type)) addresses.add(a);
  }

  void addLoopbacks() {
    add(InternetAddress.loopbackIPv4);
    add(InternetAddress.loopbackIPv6);
  }

  final host = config.host.trim();
  final parsed = host.isEmpty ? null : InternetAddress.tryParse(host);
  if (parsed != null) {
    if (parsed.address == '0.0.0.0' || parsed.address == '::') {
      addLoopbacks();
    } else {
      add(parsed);
    }
  } else if (host.isNotEmpty) {
    try {
      for (final a in await InternetAddress.lookup(host)) {
        if (a.address == '0.0.0.0' || a.address == '::') {
          addLoopbacks();
        } else {
          add(a);
        }
      }
    } on SocketException {
      // An unresolvable host cannot be listening here; loopback check below.
    }
  }
  addLoopbacks();
  for (final address in addresses) {
    Socket? socket;
    try {
      socket = await Socket.connect(address, config.port, timeout: const Duration(milliseconds: 500));
      socket.destroy();
      throw StateError('A Hub is still listening on ${address.address}:${config.port}; stop it before restoring');
    } on StateError {
      rethrow;
    } on Object {
      socket?.destroy();
    }
  }
}

Future<String> _sha256File(File file) async => (await crypto.sha256.bind(file.openRead()).first).toString();

Future<bool> _canDecryptVault(DearthDb db, String secretKey, {required bool generated}) async {
  try {
    return await SecretVault(db, secretKey, generated: generated).canDecryptExistingSecrets();
  } on Object catch (e) {
    _log.warning('Could not verify restored vault secrets: $e');
    return false;
  }
}

void _deleteSidecars(File db) {
  for (final suffix in const ['-wal', '-shm', '-journal']) {
    final sidecar = File('${db.path}$suffix');
    if (sidecar.existsSync()) {
      try {
        sidecar.deleteSync();
      } on Object {
        // Best effort cleanup.
      }
    }
  }
}

void _deleteFileAndSidecars(File db) {
  _deleteSidecars(db);
  if (db.existsSync()) {
    try {
      db.deleteSync();
    } on Object {
      // Best effort cleanup.
    }
  }
}

int _userVersion(String path) {
  final db = raw.sqlite3.open(path, mode: raw.OpenMode.readOnly);
  try {
    return db.userVersion;
  } finally {
    db.close();
  }
}
