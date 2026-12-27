import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;

import 'storage.dart';

final _log = Logger('backups');

/// One backup on disk: `dearth-<kind>-<UTC stamp>.db` (kind: nightly, manual,
/// premigration).
class BackupFile {
  BackupFile(this.file, this.kind, this.at);

  final File file;
  final String kind;
  final DateTime at;

  static final _name = RegExp(r'^dearth-([a-z]+)-(\d{4}-\d\d-\d\d)T(\d\d)-(\d\d)-(\d\d)\.db$');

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

/// Consistent online backup (`VACUUM INTO`) as `dearth-<kind>-<stamp>.db`.
/// Written under a temporary name and renamed when complete, so a backup
/// cut short (a full disk, a restart) never looks like a good one.
Future<File> writeBackup(DearthDb db, String dir, {required String kind, DateTime? now}) async {
  Directory(dir).createSync(recursive: true);
  final out = File(p.join(dir, BackupFile.nameFor(kind, now ?? DateTime.now())));
  final part = File('${out.path}.part');
  if (part.existsSync()) part.deleteSync();
  try {
    await db.customStatement('VACUUM INTO ?', [part.path]);
    return part.renameSync(out.path);
  } on Object {
    if (part.existsSync()) part.deleteSync();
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
    Directory(backupDir).createSync(recursive: true);
    final out = File(p.join(backupDir, BackupFile.nameFor('premigration', now ?? DateTime.now())));
    final part = File('${out.path}.part');
    if (part.existsSync()) part.deleteSync();
    try {
      db.execute('VACUUM INTO ?', [part.path]);
      final check = raw.sqlite3.open(part.path, mode: raw.OpenMode.readOnly);
      try {
        final verdict = check.select('PRAGMA integrity_check').map((r) => '${r.values.first}').join('; ');
        if (verdict != 'ok') throw StateError('pre-migration snapshot failed integrity check: $verdict');
      } finally {
        check.close();
      }
      part.renameSync(out.path);
    } on Object {
      if (part.existsSync()) part.deleteSync();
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
  HubBackups(this.db, this.jobs, {required this.dir, this.copyDir, this.blobDir, DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DearthDb db;
  final JobStore jobs;
  final String dir;
  final String? copyDir;
  final String? blobDir;
  final DateTime Function() _clock;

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
  Future<void> nightly() async {
    final state = {...await jobs.data(stateId)};
    final newest = BackupFile.list(dir, kind: 'nightly').firstOrNull;
    final writeNew = _nightlyDue || newest == null;
    if (!writeNew && !_pendingFailure(state)) {
      _stateCache = state;
      return; // already backed up and everything passed
    }
    final BackupFile backup;
    if (writeNew) {
      try {
        final f = await writeBackup(db, dir, kind: 'nightly', now: _clock());
        backup = BackupFile.parse(f)!;
        final keep = keepNightlies(BackupFile.list(dir, kind: 'nightly'));
        for (final old in BackupFile.list(dir, kind: 'nightly')) {
          if (!keep.contains(old.file.path)) old.file.deleteSync();
        }
        state.remove('error');
        state.remove('errorMs');
      } on Object catch (e) {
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
        state['copy'] = await _copyOff(backup, to);
        final result = state['copy'];
        if (result is Map && result['ok'] != true) failures.add('Off-box copy failed: ${result['error'] ?? 'unknown error'}');
      }
    }

    final restore = state['restore'];
    final last = restore is Map ? (restore['ms'] as num?)?.toInt() ?? 0 : 0;
    final passed = restore is Map && restore['ok'] == true;
    final dueTest = _clock().millisecondsSinceEpoch - last >= restoreEvery.inMilliseconds;
    if (writeNew ? (!passed || dueTest) : !passed) {
      state['restore'] = await testRestore(backup.file);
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
  Future<Map<String, Object?>> _copyOff(BackupFile backup, String to) async {
    final now = _clock().millisecondsSinceEpoch;
    try {
      if (!Directory(to).existsSync()) throw FileSystemException('The folder doesn’t exist (not mounted?)', to);
      await _copyFile(backup.file, File(p.join(to, p.basename(backup.file.path))));
      final there = BackupFile.list(to, kind: 'nightly');
      final keep = keepNightlies(there);
      for (final old in there) {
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
        await for (final e in Directory(from).list(recursive: true, followLinks: false)) {
          // Content-addressed originals only (`ab/<sha>`), not the variants
          // under `v/`, which the Hub makes again on demand.
          if (e is! File || !RegExp(r'^[a-f0-9]{64}$').hasMatch(p.basename(e.path))) continue;
          final rel = p.relative(e.path, from: from);
          if (rel.split(p.separator).length != 2) continue;
          final sha = p.basename(e.path);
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
          final target = File(p.join(to, 'blobs', rel));
          FileStat? dst;
          try {
            if (target.existsSync()) dst = target.statSync();
          } on Object {
            dst = null;
          }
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
              if (!sourceChecked && await _sha256File(e) != sha) {
                throw StateError('Blob $sha on the Hub does not match its content hash; not copying it off-box');
              }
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
        await jobs.write(copyVerifyStateId, data: {
          'dir': to,
          'fullMs': full ? now : savedFull,
          'blobs': entries,
        });
      }
      return {'dir': to, 'ms': now, 'ok': true, 'file': p.basename(backup.file.path), 'blobsAdded': added};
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
    to.parent.createSync(recursive: true);
    final part = File('${to.path}.part');
    try {
      await from.copy(part.path);
      try {
        part.renameSync(to.path);
      } on FileSystemException {
        // Windows will not rename over an existing file; POSIX replaces it
        // atomically, which is the normal path.
        if (to.existsSync()) to.deleteSync();
        part.renameSync(to.path);
      }
    } on Object {
      if (part.existsSync()) part.deleteSync();
      rethrow;
    }
  }

  static Future<String> _sha256File(File file) async => (await crypto.sha256.bind(file.openRead()).first).toString();

  /// Restores [backup] into a temporary database the way a real restore
  /// would open it (drift runs any migrations), checks its integrity and
  /// counts its rows. Never touches the live database.
  Future<Map<String, Object?>> testRestore(File backup) async {
    final now = _clock().millisecondsSinceEpoch;
    final tmp = Directory(p.join(dir, '.restore-test'));
    DearthDb? copy;
    try {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      tmp.createSync(recursive: true);
      final file = await backup.copy(p.join(tmp.path, 'restore.db'));
      copy = DearthDb(NativeDatabase.createInBackground(file));
      final check = await copy.customSelect('PRAGMA integrity_check').get();
      final verdict = check.map((r) => r.data.values.first).join('; ');
      if (verdict != 'ok') throw StateError('integrity check: $verdict');
      final households = await copy.select(copy.households).get();
      if (households.isEmpty) throw StateError('no household in it');
      var rows = 0;
      for (final t in copy.allTables) {
        rows += (await copy.customSelect('SELECT COUNT(*) AS n FROM "${t.actualTableName}"').getSingle()).read<int>('n');
      }
      _log.info('Test restore of ${p.basename(backup.path)}: ok, $rows rows');
      return {'ms': now, 'ok': true, 'file': p.basename(backup.path), 'rows': rows};
    } on Object catch (e) {
      _log.severe('Test restore of ${p.basename(backup.path)} failed: $e');
      return {'ms': now, 'ok': false, 'file': p.basename(backup.path), 'error': '$e'};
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
