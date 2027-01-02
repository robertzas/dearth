import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;

import 'posix_perm.dart';
import 'storage.dart';

final _log = Logger('backups');

final bool _isPosix = !Platform.isWindows;

/// Test hook: counts external `sh`/`chmod` process spawns in the backup path.
/// A large off-box copy must not fork per blob (the old fork storm).
int debugBackupProcessSpawns = 0;

/// Sets [mode] on [path] through libc directly (no per-file process spawn:
/// an off-box copy touches every blob) with a `chmod` fallback.
bool _setMode(String path, int mode) {
  if (!_isPosix) return true;
  if (setPosixMode(path, mode)) return true;
  try {
    debugBackupProcessSpawns++;
    return Process.runSync('chmod', [mode.toRadixString(8).padLeft(3, '0'), path]).exitCode == 0;
  } on Object {
    return false;
  }
}

/// Tightens [path] only when its permission bits differ, so already-private
/// files and folders cost one stat and no syscall.
void _ensureMode(String path, int mode) {
  if (!_isPosix) return;
  try {
    if ((FileStat.statSync(path).mode & 0x1FF) == mode) return;
  } on Object {
    // Missing path: let the caller/next pass handle it.
    return;
  }
  _setMode(path, mode);
}

/// Creates [dir] (and missing parents) with mode 0700 from the instant it
/// exists on POSIX, and tightens an existing one best effort.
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
  debugBackupProcessSpawns++;
  final r = Process.runSync('sh', ['-c', r'umask 077 && mkdir -p -- "$1"', 'dearth-private-dir', dir.path]);
  if (r.exitCode != 0) throw FileSystemException('Could not create a private directory', dir.path);
  _ensureMode(dir.path, 0x1C0);
}

void _createPrivateFile(File file) {
  if (!_isPosix) {
    file.createSync(exclusive: true);
    return;
  }
  // `open` with O_CREAT|O_EXCL|O_NOFOLLOW creates a brand-new regular file with
  // mode 0600 atomically: no permissive window and no following a planted
  // dangling symlink at a predictable temporary name.
  if (createPrivateFile(file.path)) return;
  debugBackupProcessSpawns++;
  final r = Process.runSync('sh', ['-c', r'umask 077 && set -C && : > "$1"', 'dearth-private-file', file.path]);
  if (r.exitCode != 0) throw FileSystemException('Could not create a private file', file.path);
  _setMode(file.path, 0x180);
}

/// Tightens existing backup files and folders best effort: older versions
/// created them under the process umask.
void _tightenTree(Directory root) {
  if (!_isPosix || !root.existsSync()) return;
  final dirs = <String>[];
  final files = <String>[];
  void walk(Directory d) {
    if ((d.statSync().mode & 0x1FF) != 0x1C0) dirs.add(d.path);
    for (final e in d.listSync(followLinks: false)) {
      if (e is Directory) {
        walk(e);
      } else if (e is File && (e.statSync().mode & 0x1FF) != 0x180) {
        files.add(e.path);
      }
    }
  }

  try {
    walk(root);
  } on FileSystemException {
    // A disappearing directory is fine; the next backup recreates it.
  }
  for (final path in dirs) {
    _setMode(path, 0x1C0);
  }
  for (final path in files) {
    _setMode(path, 0x180);
  }
}

/// Thrown internally when a stop request aborts a copy or restore phase.
class _BackupInterrupted implements Exception {
  const _BackupInterrupted(this.reason);
  final String reason;
  @override
  String toString() => reason;
}

/// One backup on disk: `dearth-<kind>-<UTC stamp>.db` (kind: nightly, manual,
/// premigration).
class BackupFile {
  BackupFile(this.file, this.kind, this.at);

  final File file;
  final String kind;
  final DateTime at;

  static final _name = RegExp(r'^dearth-([a-z]+)-(\d{4}-\d\d-\d\d)T(\d\d)-(\d\d)-(\d\d)(?:-(\d+))?\.db$');

  static String nameFor(String kind, DateTime at) {
    final stamp = at.toUtc().toIso8601String().split('.').first.replaceAll(':', '-');
    return 'dearth-$kind-$stamp.db';
  }

  static BackupFile? parse(File f) {
    final m = _name.firstMatch(p.basename(f.path));
    if (m == null) return null;
    final at = DateTime.tryParse('${m[2]}T${m[3]}:${m[4]}:${m[5]}Z');
    return at == null ? null : BackupFile(f, m[1]!, at);
  }

  /// The backups in [dir], newest first.
  static List<BackupFile> list(String dir, {String? kind}) {
    final d = Directory(dir);
    if (!d.existsSync()) return [];
    return [
      for (final f in d.listSync().whereType<File>())
        if (parse(f) case final b? when kind == null || b.kind == kind) b,
    ]..sort((a, b) => b.at.compareTo(a.at));
  }
}

/// Which nightly backups to keep (SPEC §8.7): the newest [daily], then the
/// newest backup of each of the [weekly] calendar weeks (Monday to Sunday,
/// UTC) older than those. The weeklies are dailies that are kept longer, so
/// they cost no extra copies.
Set<String> keepNightlies(List<BackupFile> files, {int daily = 14, int weekly = 8}) {
  final sorted = [...files]..sort((a, b) => b.at.compareTo(a.at));
  String week(DateTime t) {
    final d = DateTime.utc(t.year, t.month, t.day);
    return d.subtract(Duration(days: d.weekday - 1)).toIso8601String();
  }

  final keep = {for (final f in sorted.take(daily)) f.file.path};
  final weeks = {for (final f in sorted.take(daily)) week(f.at)};
  var weeklies = 0;
  for (final f in sorted.skip(daily)) {
    if (weeklies >= weekly) break;
    if (weeks.add(week(f.at))) {
      keep.add(f.file.path);
      weeklies++;
    }
  }
  return keep;
}

var _backupPartSequence = 0;

String _backupPartToken() => '$pid-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${(_backupPartSequence++).toRadixString(36)}-${randomToken(bytes: 8)}';

void _deleteBestEffort(File file) {
  try {
    if (file.existsSync()) file.deleteSync();
  } on Object {
    // Already gone or not removable: cleanup must not hide the real failure.
  }
}

/// Picks a final backup name no other attempt uses, reserving it with a
/// sibling `.lock` created exclusively so same-second backups never overwrite
/// each other. The collision suffix keeps [BackupFile.parse] valid.
({File file, File lock}) _reserveBackupName(String dir, String kind, DateTime at) {
  final base = BackupFile.nameFor(kind, at);
  final stem = base.substring(0, base.length - '.db'.length);
  for (var i = 1; i <= 10000; i++) {
    final candidate = File(p.join(dir, i == 1 ? base : '$stem-$i.db'));
    if (candidate.existsSync()) continue;
    final lock = File('${candidate.path}.lock');
    try {
      lock.createSync(exclusive: true);
      _ensureMode(lock.path, 0x180);
    } on FileSystemException {
      continue;
    }
    if (candidate.existsSync()) {
      _deleteBestEffort(lock);
      continue;
    }
    return (file: candidate, lock: lock);
  }
  throw StateError('Could not choose a unique backup file name');
}

/// Consistent online backup (`VACUUM INTO`) as `dearth-<kind>-<stamp>.db`.
/// Written under a unique temporary name and renamed atomically to an
/// exclusively reserved destination when complete, so a backup cut short or
/// another concurrent attempt never looks like a good one or deletes its part.
Future<File> writeBackup(DearthDb db, String dir, {required String kind, DateTime? now}) async {
  _preparePrivateDir(Directory(dir));
  _tightenTree(Directory(dir));
  final at = now ?? DateTime.now();
  final part = File(p.join(dir, '${BackupFile.nameFor(kind, at)}.${_backupPartToken()}.part'));
  File? lock;
  try {
    // An empty 0600 part lets `VACUUM INTO` write into a protected file from
    // the first byte instead of creating one under the process umask.
    _createPrivateFile(part);
    await db.customStatement('VACUUM INTO ?', [part.path]);
    _ensureMode(part.path, 0x180);
    final reserved = _reserveBackupName(dir, kind, at);
    lock = reserved.lock;
    final renamed = part.renameSync(reserved.file.path);
    _ensureMode(renamed.path, 0x180);
    _deleteBestEffort(lock);
    lock = null;
    return renamed;
  } on Object {
    _deleteBestEffort(part);
    if (lock != null) _deleteBestEffort(lock);
    rethrow;
  }
}

/// Before drift upgrades the Hub database's schema, a copy at the old version
/// (SPEC §8.7): an upgrade that goes wrong can be undone by hand. Written as
/// `.part`, integrity-checked, then renamed atomically (OPS-2), so a crash
/// mid-snapshot can never leave a corrupt file looking like a good backup.
/// Returns the snapshot, or null when the file is new or already current.
File? snapshotBeforeMigration(String dbPath, String backupDir, {int target = DearthDb.currentSchemaVersion, DateTime? now}) {
  if (!File(dbPath).existsSync()) return null;
  final db = raw.sqlite3.open(dbPath);
  try {
    final from = db.userVersion;
    if (from == 0 || from >= target) return null;
    _preparePrivateDir(Directory(backupDir));
    _tightenTree(Directory(backupDir));
    final at = now ?? DateTime.now();
    final part = File(p.join(backupDir, '${BackupFile.nameFor('premigration', at)}.${_backupPartToken()}.part'));
    final File out;
    File? lock;
    try {
      _createPrivateFile(part);
      db.execute('VACUUM INTO ?', [part.path]);
      final check = raw.sqlite3.open(part.path, mode: raw.OpenMode.readOnly);
      try {
        final verdict = check.select('PRAGMA integrity_check').map((r) => '${r.values.first}').join('; ');
        if (verdict != 'ok') throw StateError('pre-migration snapshot failed integrity check: $verdict');
      } finally {
        check.close();
      }
      _ensureMode(part.path, 0x180);
      final reserved = _reserveBackupName(backupDir, 'premigration', at);
      lock = reserved.lock;
      final renamed = part.renameSync(reserved.file.path);
      _ensureMode(renamed.path, 0x180);
      _deleteBestEffort(lock);
      lock = null;
      out = renamed;
    } on Object {
      _deleteBestEffort(part);
      if (lock != null) _deleteBestEffort(lock);
      rethrow;
    }
    _log.info('Schema $from → $target: saved the old database as ${out.path}');
    for (final old in BackupFile.list(backupDir, kind: 'premigration').skip(5)) {
      old.file.deleteSync();
    }
    return out;
  } finally {
    db.close();
  }
}

/// The Hub's backups (SPEC §8.7): nightly `VACUUM INTO` snapshots kept as 14
/// dailies + 8 weeklies, an optional copy off the Hub's disk
/// (`DEARTH_BACKUP_COPY_DIR`: a mounted NAS folder, with the blobs), and a
/// weekly test restore of the newest one. What happened is kept in
/// `job_states` under [stateId] and shown in Settings → Hub.
class HubBackups {
  HubBackups(this.db, this.jobs, {required this.dir, this.copyDir, this.blobDir, DateTime Function()? clock}) : _clock = clock ?? DateTime.now {
    _tightenTree(Directory(dir));
  }

  final DearthDb db;
  final JobStore jobs;
  final String dir;
  final String? copyDir;
  final String? blobDir;
  final DateTime Function() _clock;

  /// Test-only hook awaited at cooperative stop points inside the off-box copy
  /// and restore drill, so a test can pause a phase and request stop.
  Future<void> Function(String phase)? debugPauseAt;

  static const stateId = 'backups';

  /// Off-box blob verification manifest: per sha, the source and target
  /// size+mtime that were last verified, plus when the whole library was last
  /// scrubbed. A normal nightly checks metadata and only hashes new/changed
  /// blobs; the periodic full scrub re-checks content (OPS-2).
  static const copyVerifyStateId = 'backupCopyVerify';
  static const fullVerifyEvery = Duration(days: 7);

  /// A nightly backup is due when the newest is older than this: a Hub that
  /// restarts often (updates) still backs up once a night, and a rerun
  /// doesn't make a second one.
  static const dueAfter = Duration(hours: 20);
  static const restoreEvery = Duration(days: 7);
  static const keepManual = 10;

  /// Last state read/written, so the synchronous [due] getter can also see a
  /// failed copy/restore that still needs its one-hour retry (OPS-2).
  Map<String, Object?>? _stateCache;

  bool get _nightlyDue {
    final newest = BackupFile.list(dir, kind: 'nightly').firstOrNull;
    return newest == null || _clock().difference(newest.at) >= dueAfter;
  }

  bool _pendingFailure(Map<String, Object?>? state) {
    if (state == null) return false;
    final copy = state['copy'];
    final copyFailed = copyDir != null && copy is Map && copy['ok'] != true;
    final restore = state['restore'];
    final restoreFailed = restore is Map && restore['ok'] != true;
    return copyFailed || restoreFailed;
  }

  /// True when maintenance should back up now: a new nightly is due, or the
  /// newest nightly still has a failed off-box copy or restore drill to retry.
  bool get due => _nightlyDue || _pendingFailure(_stateCache);

  /// Like [due], but also reads the persisted state after a restart, when
  /// nothing has populated [_stateCache] yet.
  Future<bool> get dueNow async {
    if (_nightlyDue) return true;
    final state = await jobs.data(stateId);
    _stateCache = state;
    return _pendingFailure(state);
  }

  /// The nightly backup, its off-box copy and (weekly) the test restore.
  /// Each step records its own outcome; a failed backup throws after that,
  /// so the job shows the error too.
  ///
  /// When the nightly file is fresh but a copy/restore failed, this retries
  /// only the failed steps for the newest nightly instead of writing a
  /// second backup file (OPS-2).
  Future<void> nightly({bool Function()? shouldStop}) async {
    bool stopped() => shouldStop?.call() ?? false;
    final state = {...await jobs.data(stateId)};
    final newest = BackupFile.list(dir, kind: 'nightly').firstOrNull;
    final writeNew = _nightlyDue || newest == null;
    if (!writeNew && !_pendingFailure(state)) {
      _stateCache = state;
      return; // already backed up and everything passed
    }
    if (stopped()) {
      _log.info('Nightly backup deferred: the Hub is stopping');
      _stateCache = state;
      return;
    }
    final BackupFile backup;
    if (writeNew) {
      try {
        final f = await writeBackup(db, dir, kind: 'nightly', now: _clock());
        backup = BackupFile.parse(f)!;
        final keep = keepNightlies(BackupFile.list(dir, kind: 'nightly'));
        for (final old in BackupFile.list(dir, kind: 'nightly')) {
          if (stopped()) break;
          if (!keep.contains(old.file.path)) old.file.deleteSync();
        }
        state.remove('error');
        state.remove('errorMs');
      } on Object catch (e) {
        if (stopped()) {
          _log.info('Nightly backup interrupted while stopping: $e');
          _stateCache = state;
          return;
        }
        _log.warning('Nightly backup failed: $e');
        final failed = {...state, 'error': '$e', 'errorMs': _clock().millisecondsSinceEpoch};
        await jobs.write(stateId, data: failed);
        _stateCache = failed;
        rethrow;
      }
    } else {
      backup = newest;
    }

    final failures = <String>[];
    if (copyDir case final to?) {
      final copy = state['copy'];
      final copyCurrent = copy is Map && copy['ok'] == true && copy['file'] == p.basename(backup.file.path);
      if (writeNew || !copyCurrent) {
        if (stopped()) {
          // Keep the step pending/retryable rather than recording success.
          state['copy'] = {
            'dir': to,
            'ms': _clock().millisecondsSinceEpoch,
            'ok': false,
            'error': 'interrupted by shutdown',
            'interrupted': true,
          };
        } else {
          state['copy'] = await _copyOff(backup, to, shouldStop: shouldStop);
        }
        final result = state['copy'];
        if (result is Map && result['ok'] != true) failures.add('Off-box copy failed: ${result['error'] ?? 'unknown error'}');
      }
    }

    final restore = state['restore'];
    final last = restore is Map ? (restore['ms'] as num?)?.toInt() ?? 0 : 0;
    final passed = restore is Map && restore['ok'] == true;
    final dueTest = _clock().millisecondsSinceEpoch - last >= restoreEvery.inMilliseconds;
    if (writeNew ? (!passed || dueTest) : !passed) {
      if (stopped()) {
        state['restore'] = {
          'ms': _clock().millisecondsSinceEpoch,
          'ok': false,
          'file': p.basename(backup.file.path),
          'error': 'interrupted by shutdown',
          'interrupted': true,
        };
      } else {
        state['restore'] = await testRestore(backup.file, shouldStop: shouldStop);
      }
      final test = state['restore'];
      if (test is Map && test['ok'] != true) failures.add('Restore test failed: ${test['error'] ?? 'unknown error'}');
    }
    await jobs.write(stateId, data: state);
    _stateCache = state;
    // A copy or restore drill failure must fail the maintenance run (OPS-2):
    // otherwise the scheduler records success and waits until tomorrow.
    if (failures.isNotEmpty) throw StateError(failures.join('; '));
  }

  /// A grown-up's "Back up now": kept apart from the nightlies (the newest 10).
  Future<File> manual() async {
    final f = await writeBackup(db, dir, kind: 'manual', now: _clock());
    for (final old in BackupFile.list(dir, kind: 'manual').skip(keepManual)) {
      old.file.deleteSync();
    }
    return f;
  }

  /// Copies [backup] into [to] (same retention there) and adds the blobs it
  /// lacks: photos, drawings and recordings live only as blobs, and a
  /// database without them restores half a household. Blobs are only added,
  /// never removed: an older backup may still point at one the Hub has since
  /// cleaned up. [to] must exist: a NAS folder that isn't mounted must not
  /// fill the container's own disk instead.
  Future<Map<String, Object?>> _copyOff(BackupFile backup, String to, {bool Function()? shouldStop}) async {
    final now = _clock().millisecondsSinceEpoch;
    bool stopped() => shouldStop?.call() ?? false;
    void checkStop() {
      if (stopped()) throw const _BackupInterrupted('interrupted by shutdown');
    }

    Future<void> pause(String phase) async {
      final hook = debugPauseAt;
      if (hook != null) await hook(phase);
    }

    try {
      if (!Directory(to).existsSync()) throw FileSystemException('The folder doesn’t exist (not mounted?)', to);
      await pause('copy');
      checkStop();
      await _copyFile(backup.file, File(p.join(to, p.basename(backup.file.path))));
      checkStop();
      final there = BackupFile.list(to, kind: 'nightly');
      final keep = keepNightlies(there);
      for (final old in there) {
        checkStop();
        if (!keep.contains(old.file.path)) old.file.deleteSync();
      }
      var added = 0;
      if (blobDir case final from? when Directory(from).existsSync()) {
        final saved = await jobs.data(copyVerifyStateId);
        final sameDir = saved['dir'] == to;
        final savedBlobs = sameDir && saved['blobs'] is Map ? saved['blobs']! as Map : const <Object?, Object?>{};
        final savedFull = sameDir ? (saved['fullMs'] as num?)?.toInt() ?? 0 : 0;
        final full = savedFull == 0 || now - savedFull >= fullVerifyEvery.inMilliseconds;
        final entries = <String, Map<String, Object?>>{};
        var ensuredBlobsRoot = false;
        await for (final e in Directory(from).list(recursive: true, followLinks: false)) {
          // Content-addressed originals only (`ab/<sha>`), not the variants
          // under `v/`, which the Hub makes again on demand.
          if (e is! File || !RegExp(r'^[a-f0-9]{64}$').hasMatch(p.basename(e.path))) continue;
          final rel = p.relative(e.path, from: from);
          if (rel.split(p.separator).length != 2) continue;
          final sha = p.basename(e.path);
          await pause('copy:$sha');
          checkStop();
          final src = e.statSync();
          final cached = full ? null : _copyMeta(savedBlobs[sha]);
          final srcMatched = cached != null && cached.srcSize == src.size && cached.srcMtimeUs == src.modified.microsecondsSinceEpoch;
          var sourceChecked = false;
          // Verify an unverified/changed Hub original before touching the
          // target: a corrupt source must fail the copy, never be propagated.
          if (!srcMatched) {
            if (await _sha256File(e) != sha) {
              throw StateError('Blob $sha on the Hub does not match its content hash; not copying it off-box');
            }
            sourceChecked = true;
          }
          if (!ensuredBlobsRoot) {
            _preparePrivateDir(Directory(p.join(to, 'blobs')));
            ensuredBlobsRoot = true;
          }
          final target = File(p.join(to, 'blobs', rel));
          FileStat? dst;
          try {
            if (target.existsSync()) dst = target.statSync();
          } on Object {
            dst = null;
          }
          if (dst != null && _isPosix && (dst.mode & 0x1FF) != 0x180) _ensureMode(target.path, 0x180);
          final dstMeta = dst == null ? null : _copyStatMeta(dst);
          final dstTrusted = srcMatched &&
              dstMeta != null &&
              cached.dstSize == dstMeta.size &&
              cached.dstMtimeUs == dstMeta.modifiedUs;
          if (!dstTrusted) {
            // Compare content, not length: a same-size corrupt NAS blob must
            // be repaired so a restore from this copy can succeed.
            var intact = false;
            if (dstMeta != null) {
              try {
                intact = await _sha256File(target) == sha;
              } on Object {
                intact = false;
              }
            }
            if (!intact) {
              // The target copy path re-checks the source if it was trusted
              // only from unchanged metadata (e.g. a deleted NAS blob).
              checkStop();
              if (!sourceChecked && await _sha256File(e) != sha) {
                throw StateError('Blob $sha on the Hub does not match its content hash; not copying it off-box');
              }
              checkStop();
              await _copyFile(e, target);
              if (await _sha256File(target) != sha) {
                throw StateError('Off-box blob $sha did not verify after copying');
              }
              added++;
            }
          }
          final after = target.statSync();
          entries[sha] = {
            'srcSize': src.size,
            'srcMtimeUs': src.modified.microsecondsSinceEpoch,
            'dstSize': after.size,
            'dstMtimeUs': after.modified.microsecondsSinceEpoch,
          };
        }
        checkStop();
        await jobs.write(copyVerifyStateId, data: {
          'dir': to,
          'fullMs': full ? now : savedFull,
          'blobs': entries,
        });
      }
      checkStop();
      return {'dir': to, 'ms': now, 'ok': true, 'file': p.basename(backup.file.path), 'blobsAdded': added};
    } on _BackupInterrupted catch (e) {
      _log.info('Off-box copy to $to interrupted: ${e.reason}');
      return {'dir': to, 'ms': now, 'ok': false, 'error': e.reason, 'interrupted': true};
    } on Object catch (e) {
      _log.warning('Copying the backup to $to failed: $e');
      return {'dir': to, 'ms': now, 'ok': false, 'error': '$e'};
    }
  }

  static ({int size, int modifiedUs}) _copyStatMeta(FileStat stat) => (size: stat.size, modifiedUs: stat.modified.microsecondsSinceEpoch);

  static ({int srcSize, int srcMtimeUs, int dstSize, int dstMtimeUs})? _copyMeta(Object? raw) {
    if (raw is! Map) return null;
    int? read(String key) {
      final v = raw[key];
      return v is num ? v.toInt() : null;
    }

    final srcSize = read('srcSize');
    final srcMtimeUs = read('srcMtimeUs');
    final dstSize = read('dstSize');
    final dstMtimeUs = read('dstMtimeUs');
    if (srcSize == null || srcMtimeUs == null || dstSize == null || dstMtimeUs == null) return null;
    return (srcSize: srcSize, srcMtimeUs: srcMtimeUs, dstSize: dstSize, dstMtimeUs: dstMtimeUs);
  }

  static Future<void> _copyFile(File from, File to) async {
    _preparePrivateDir(Directory(p.dirname(to.path)));
    // A random, symlink-safe temporary name: concurrent copies (badge retry,
    // another Hub, an off-box race) never share or delete each other's part,
    // and a planted dangling symlink at any predictable name is never followed.
    final part = File('${to.path}.${randomToken(bytes: 12)}.part');
    try {
      _createPrivateFile(part);
      await from.copy(part.path);
      _ensureMode(part.path, 0x180);
      try {
        part.renameSync(to.path);
      } on FileSystemException {
        // Windows will not rename over an existing file; POSIX replaces it
        // atomically, which is the normal path.
        if (to.existsSync()) to.deleteSync();
        part.renameSync(to.path);
      }
      _ensureMode(to.path, 0x180);
    } on Object {
      _deleteBestEffort(part);
      rethrow;
    }
  }

  static Future<String> _sha256File(File file) async => (await crypto.sha256.bind(file.openRead()).first).toString();

  /// Restores [backup] into a temporary database the way a real restore
  /// would open it (drift runs any migrations), checks its integrity and
  /// counts its rows. Never touches the live database.
  Future<Map<String, Object?>> testRestore(File backup, {bool Function()? shouldStop}) async {
    final now = _clock().millisecondsSinceEpoch;
    final name = p.basename(backup.path);
    bool stopped() => shouldStop?.call() ?? false;
    void checkStop() {
      if (stopped()) throw const _BackupInterrupted('interrupted by shutdown');
    }

    final tmp = Directory(p.join(dir, '.restore-test'));
    DearthDb? copy;
    try {
      final hook = debugPauseAt;
      if (hook != null) await hook('restore');
      checkStop();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      _preparePrivateDir(tmp);
      final file = File(p.join(tmp.path, 'restore.db'));
      _createPrivateFile(file);
      await backup.copy(file.path);
      _ensureMode(file.path, 0x180);
      checkStop();
      copy = DearthDb(NativeDatabase.createInBackground(file));
      final check = await copy.customSelect('PRAGMA integrity_check').get();
      final verdict = check.map((r) => r.data.values.first).join('; ');
      if (verdict != 'ok') throw StateError('integrity check: $verdict');
      checkStop();
      final households = await copy.select(copy.households).get();
      if (households.isEmpty) throw StateError('no household in it');
      var rows = 0;
      for (final t in copy.allTables) {
        checkStop();
        rows += (await copy.customSelect('SELECT COUNT(*) AS n FROM "${t.actualTableName}"').getSingle()).read<int>('n');
      }
      checkStop();
      _log.info('Test restore of $name: ok, $rows rows');
      return {'ms': now, 'ok': true, 'file': name, 'rows': rows};
    } on _BackupInterrupted catch (e) {
      _log.info('Test restore of $name interrupted: ${e.reason}');
      return {'ms': now, 'ok': false, 'file': name, 'error': e.reason, 'interrupted': true};
    } on Object catch (e) {
      _log.severe('Test restore of $name failed: $e');
      return {'ms': now, 'ok': false, 'file': name, 'error': '$e'};
    } finally {
      await copy?.close();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    }
  }

  /// For `/api/admin/status`: the newest good backup (nightly or manual),
  /// how many are kept, the last failure, the off-box copy and the last test
  /// restore.
  Future<Map<String, Object?>> status() async {
    final state = await jobs.data(stateId);
    _stateCache = state;
    final kept = [...BackupFile.list(dir, kind: 'nightly'), ...BackupFile.list(dir, kind: 'manual')]..sort((a, b) => b.at.compareTo(a.at));
    final newest = kept.firstOrNull;
    final newestNightly = BackupFile.list(dir, kind: 'nightly').firstOrNull;
    final newestManual = BackupFile.list(dir, kind: 'manual').firstOrNull;
    final errorMs = (state['errorMs'] as num?)?.toInt();
    return {
      'lastMs': newest?.at.millisecondsSinceEpoch,
      'lastBytes': newest?.file.lengthSync(),
      'lastKind': newest?.kind,
      'count': kept.length,
      'oldestMs': kept.lastOrNull?.at.millisecondsSinceEpoch,
      // Nightly freshness is tracked separately from manual backups (OPS-2):
      // a manual backup must not make a stale nightly schedule look healthy.
      'nightly': {
        'lastMs': newestNightly?.at.millisecondsSinceEpoch,
        'ageHours': newestNightly == null ? null : (_clock().difference(newestNightly.at).inMinutes / 60).toStringAsFixed(1),
        'due': due,
      },
      'manual': {'lastMs': newestManual?.at.millisecondsSinceEpoch, 'count': BackupFile.list(dir, kind: 'manual').length},
      // A failure older than the newest good backup is history.
      if (errorMs != null && errorMs > (newest?.at.millisecondsSinceEpoch ?? 0)) ...{'error': state['error'], 'errorMs': errorMs},
      'copyConfigured': copyDir != null,
      'copy': state['copy'],
      'restore': state['restore'],
    };
  }
}
