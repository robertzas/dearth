import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import 'backups.dart';

final _log = Logger('storage');

/// A stored vault row exists but cannot be opened with this vault's key.
class SecretDecryptException implements Exception {
  const SecretDecryptException(this.id, this.reason);
  final String id;
  final String reason;

  @override
  String toString() => 'Secret "$id" cannot be decrypted: $reason';
}

bool get _isPosix => !Platform.isWindows;

bool _chmodSync(String path, String mode) {
  if (!_isPosix) return true;
  try {
    return Process.runSync('chmod', [mode, path]).exitCode == 0;
  } on Object {
    return false;
  }
}

/// Creates [dir] (and missing parents) at mode 0700 on POSIX and tightens an
/// existing directory, so the family database and its WAL sidecars never sit
/// in a group/world-readable folder (SEC-6/SPEC §14.5).
void _preparePrivateDirectory(Directory dir) {
  if (!_isPosix) {
    dir.createSync(recursive: true);
    return;
  }
  final r = Process.runSync('sh', ['-c', r'umask 077 && mkdir -p -- "$1"', 'dearth-private-dir', dir.path]);
  if (r.exitCode != 0 || !_chmodSync(dir.path, '700')) {
    throw FileSystemException('Could not protect the Hub data directory', dir.path);
  }
}

/// Creates an empty [file] at mode 0600 from the first moment it exists on
/// POSIX (exclusive create). Returns false when it already exists.
bool _createPrivateEmptyFile(File file) {
  if (_isPosix) {
    final r = Process.runSync('sh', ['-c', r'umask 077 && set -C && : > "$1"', 'dearth-private-file', file.path]);
    if (r.exitCode == 0) return true;
    if (file.existsSync()) return false;
    throw FileSystemException('Could not create a private file', file.path);
  }
  try {
    file.createSync(exclusive: true);
    return true;
  } on FileSystemException {
    if (file.existsSync()) return false;
    rethrow;
  }
}

/// Sidecars that belong to a live SQLite database file. The rollback journal
/// (`-journal`) is included with WAL's sidecars because leaving an old journal
/// beside a newly restored database could make SQLite replay it over new data.
const List<String> _dbFileSuffixes = ['', '-wal', '-shm', '-journal'];

/// Path of the crash-recovery marker a restore writes before moving the live
/// database aside (OPS-2). Its existence tells the next start to finish or
/// undo an interrupted swap instead of booting a fresh empty household.
String restoreSwapMarkerPath(String dbPath) => '${p.normalize(p.absolute(dbPath))}.restore.swapping';

/// Recovers a live database swap interrupted by a crash or failed rollback.
/// If the old main database was moved to `.before-restore` and no new database
/// was installed, the old files go back; if only sidecars were moved before
/// the main database moved, those sidecars go back. A completed swap keeps
/// the new live database and its `.before-restore` copy.
void recoverInterruptedRestore(String dbPath) {
  final absDb = p.normalize(p.absolute(dbPath));
  final marker = File('$absDb.restore.swapping');
  if (!marker.existsSync()) return;
  final before = '$absDb.before-restore';
  final beforeMain = File(before);
  final liveMain = File(absDb);
  if (beforeMain.existsSync() && !liveMain.existsSync()) {
    // Crash after the old main database moved out, before the restored one
    // was renamed in: put the old database and every moved sidecar back.
    for (final suffix in _dbFileSuffixes) {
      final old = File('$before$suffix');
      if (!old.existsSync()) continue;
      final live = File('$absDb$suffix');
      if (live.existsSync()) continue;
      try {
        old.renameSync(live.path);
      } on Object catch (e) {
        _log.severe('Could not recover $live.path from an interrupted restore: $e');
        throw StateError('Restore recovery failed for $live.path; it is still at ${old.path}');
      }
    }
    _tightenDatabaseFiles(absDb);
  } else if (!beforeMain.existsSync() && liveMain.existsSync()) {
    // Crash during the sidecar move before the main database moved: undo the
    // sidecar renames that had already happened.
    for (final suffix in _dbFileSuffixes.skip(1)) {
      final old = File('$before$suffix');
      if (!old.existsSync()) continue;
      final live = File('$absDb$suffix');
      if (live.existsSync()) continue;
      try {
        old.renameSync(live.path);
      } on Object catch (e) {
        _log.severe('Could not recover $live.path from an interrupted restore: $e');
        throw StateError('Restore recovery failed for $live.path; it is still at ${old.path}');
      }
    }
    _tightenDatabaseFiles(absDb);
  }
  try {
    marker.deleteSync();
  } on Object catch (e) {
    _log.warning('Could not remove restore marker ${marker.path}: $e');
  }
}

/// Tightens the SQLite database and its WAL/SHM/journal sidecars to 0600.
void _tightenDatabaseFiles(String dbPath) {
  if (!_isPosix) return;
  for (final suffix in const ['', '-wal', '-shm', '-journal']) {
    final file = File('$dbPath$suffix');
    if (file.existsSync() && !_chmodSync(file.path, '600')) {
      _log.warning('Could not restrict ${file.path} to mode 600');
    }
  }
}

/// Opens the Hub database (SPEC §8.1). SQLite with WAL by default; Postgres
/// via `DEARTH_DB_URL` is planned (drift_postgres; ROADMAP OWN-3) and
/// setting it fails startup while parsing the Hub config. With
/// [backupDir], a database at an older schema is copied there before drift
/// upgrades it (SPEC §8.7).
DearthDb openHubDatabase({String? path, bool inMemory = false, String? backupDir}) {
  if (inMemory) return DearthDb(NativeDatabase.memory());
  final file = File(path!);
  _preparePrivateDirectory(file.parent);
  recoverInterruptedRestore(file.path);
  // Create the database file at 0600 before SQLite opens it; SQLite creates
  // WAL/SHM sidecars with permissions derived from it, and setup tightens
  // them too once they exist.
  if (!file.existsSync()) _createPrivateEmptyFile(file);
  final dbPath = file.absolute.path;
  _tightenDatabaseFiles(dbPath);
  if (backupDir != null) snapshotBeforeMigration(file.path, backupDir);
  return DearthDb(NativeDatabase.createInBackground(
    file,
    setup: (db) {
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA synchronous = NORMAL');
      db.execute('PRAGMA busy_timeout = 5000');
      _tightenDatabaseFiles(dbPath);
    },
  ));
}

/// AES-256-GCM vault for integration secrets (SPEC §9.5). Values are stored
/// in the `secrets` table and never synced to devices.
///
/// The key: only a Hub-generated `secret.key` (256 random bits) is used as
/// its SHA-256; callers must pass `generated: true` for that source. Any
/// key someone supplied (DEARTH_SECRET_KEY, DEARTH_SECRET_KEY_FILE or a direct
/// caller) is stretched with a salted PBKDF2 (the admin password's 120k
/// iterations) and those seals carry a `v2:` prefix — even when the key looks
/// like 64 hex characters (finding 10). Backups are plain copies of the
/// database, so key shape is not evidence of entropy. Older seals still open
/// and are re-sealed when read.
class SecretVault {
  SecretVault(this.db, String masterKey, {bool generated = false})
      : _master = masterKey,
        _chosen = !generated,
        _plainKey = Sha256().hash(utf8.encode(masterKey)).then((h) => SecretKey(h.bytes));

  final DearthDb db;
  final String _master;
  final bool _chosen;
  final Future<SecretKey> _plainKey;
  Future<SecretKey>? _stretched;
  final _algo = AesGcm.with256bits();

  static const _v2 = 'v2:';

  Future<SecretKey> _stretchedKey({bool createSalt = true}) async {
    final cached = _stretched;
    if (cached != null) {
      try {
        return await cached;
      } on Object {
        // A transient derivation failure must not wedge the vault for ever.
        if (identical(_stretched, cached)) _stretched = null;
        rethrow;
      }
    }
    final future = () async {
      var salt = await db.kvGet('vault.salt');
      if (salt == null) {
        // Verification before startup must not change the database; without
        // a stored salt no v2 seal can have been made by this key (HUB-05).
        if (!createSalt) throw const FormatException('Vault salt is missing');
        final r = Random.secure();
        salt = base64.encode([for (var i = 0; i < 16; i++) r.nextInt(256)]);
        await db.kvSet('vault.salt', salt);
      }
      return Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 120000, bits: 256).deriveKeyFromPassword(password: _master, nonce: base64.decode(salt));
    }();
    _stretched = future;
    try {
      return await future;
    } on Object {
      if (identical(_stretched, future)) _stretched = null;
      rethrow;
    }
  }

  Future<String> _encrypt(String plain) async {
    final box = await _algo.encrypt(utf8.encode(plain), secretKey: _chosen ? await _stretchedKey() : await _plainKey);
    final sealed = base64.encode([...box.nonce, ...box.cipherText, ...box.mac.bytes]);
    return _chosen ? '$_v2$sealed' : sealed;
  }

  Future<String> _decrypt(String sealed, {bool createSalt = true}) async {
    final v2 = sealed.startsWith(_v2);
    final List<int> bytes;
    try {
      bytes = base64.decode(v2 ? sealed.substring(_v2.length) : sealed);
    } on FormatException {
      throw const FormatException('Secret envelope is not valid base64');
    }
    if (bytes.length < 28) throw const FormatException('Secret envelope is too short');
    final nonce = bytes.sublist(0, 12);
    final mac = bytes.sublist(bytes.length - 16);
    final cipher = bytes.sublist(12, bytes.length - 16);
    final clear = await _algo.decrypt(SecretBox(cipher, nonce: nonce, mac: Mac(mac)), secretKey: v2 ? await _stretchedKey(createSalt: createSalt) : await _plainKey);
    return utf8.decode(clear);
  }

  Future<void> put(String id, String value) async {
    await db.into(db.secrets).insertOnConflictUpdate(
          SecretEntry(id: id, value: await _encrypt(value), updatedMs: DateTime.now().millisecondsSinceEpoch),
        );
  }

  Future<String?> get(String id) async {
    final row = await (db.select(db.secrets)..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    try {
      final value = await _decrypt(row.value);
      // Sealed before chosen keys were stretched: seal it again.
      if (_chosen && !row.value.startsWith(_v2)) await put(id, value);
      return value;
    } on SecretBoxAuthenticationError {
      _log.severe('Secret "$id" could not be decrypted (wrong DEARTH_SECRET_KEY?)');
      return null;
    } on FormatException catch (e) {
      _log.severe('Secret "$id" is corrupt or encrypted with another key: ${e.message}');
      return null;
    } on RangeError catch (e) {
      _log.severe('Secret "$id" is corrupt or encrypted with another key: $e');
      return null;
    }
  }

  /// Like [get], but a row that exists and cannot be decrypted throws
  /// [SecretDecryptException] instead of looking absent (HUB-05). Writes such
  /// as the admin password must use this so a wrong key cannot overwrite an
  /// unreadable secret.
  Future<String?> getStrict(String id) async {
    final row = await (db.select(db.secrets)..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    try {
      final value = await _decrypt(row.value);
      // Sealed before chosen keys were stretched: seal it again.
      if (_chosen && !row.value.startsWith(_v2)) await put(id, value);
      return value;
    } on SecretBoxAuthenticationError {
      throw SecretDecryptException(id, 'wrong DEARTH_SECRET_KEY?');
    } on FormatException catch (e) {
      throw SecretDecryptException(id, 'corrupt or encrypted with another key: ${e.message}');
    } on RangeError catch (e) {
      throw SecretDecryptException(id, 'corrupt or encrypted with another key: $e');
    }
  }

  /// IDs of existing secret rows this vault's key cannot decrypt (HUB-05).
  /// Reads without re-sealing or creating a salt so startup can fail closed
  /// before writing anything.
  Future<List<String>> undecryptableIds() async {
    final rows = await db.select(db.secrets).get();
    final out = <String>[];
    for (final row in rows) {
      try {
        await _decrypt(row.value, createSalt: false);
      } on SecretBoxAuthenticationError {
        out.add(row.id);
      } on FormatException {
        out.add(row.id);
      } on RangeError {
        out.add(row.id);
      }
    }
    return out;
  }

  /// Whether every stored secret opens with this vault's key.
  Future<bool> canDecryptExistingSecrets() async => (await undecryptableIds()).isEmpty;

  Future<Map<String, Object?>?> getJson(String id) async {
    final v = await get(id);
    if (v == null) return null;
    try {
      final d = jsonDecode(v);
      return d is Map<String, Object?> ? d : null;
    } on FormatException catch (e) {
      _log.severe('Secret "$id" holds malformed JSON: ${e.message}');
      return null;
    }
  }

  Future<void> putJson(String id, Map<String, Object?> value) => put(id, jsonEncode(value));

  Future<void> remove(String id) => (db.delete(db.secrets)..where((t) => t.id.equals(id))).go();

  Future<List<String>> ids({String prefix = ''}) async =>
      [for (final r in await db.select(db.secrets).get()) if (r.id.startsWith(prefix)) r.id];
}

/// Small typed accessors for `job_states` (cursors, sync tokens, health).
class JobStore {
  JobStore(this.db);
  final DearthDb db;

  Future<JobState?> read(String id) => (db.select(db.jobStates)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<Map<String, Object?>> data(String id) async => decodeJsonMap((await read(id))?.data);

  Future<void> write(String id, {Map<String, Object?>? data, int? lastRunMs, int? lastOkMs, String? lastError, bool clearError = false}) async {
    // Read-modify-write in one transaction so concurrent job reports cannot
    // overwrite each other with stale copies (HUB-6).
    await db.transaction(() async {
      final current = await read(id);
      await db.into(db.jobStates).insertOnConflictUpdate(JobStatesCompanion(
            id: Value(id),
            data: Value(data == null ? (current?.data ?? '{}') : jsonEncode(data)),
            lastRunMs: Value(lastRunMs ?? current?.lastRunMs),
            lastOkMs: Value(lastOkMs ?? current?.lastOkMs),
            lastError: Value(clearError ? null : (lastError ?? current?.lastError)),
          ));
    });
  }
}
