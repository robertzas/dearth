import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../sync/hub_api.dart';

/// A user-accessible backup file for a Solo household (OPS-9): one header line
/// with the export's rows, then one line per referenced blob (base64). Written
/// under a `.part` name and renamed when complete. Plaintext family data (but
/// never grown-up PIN hashes) — protected with 0600 permissions on POSIX.
const String kSoloBackupFormat = 'dearth-solo-backup';
const int kSoloBackupVersion = 1;

/// Per-picture and header caps so a damaged or hostile backup cannot exhaust
/// the device's memory (SEC-5/OPS-9). They match the Hub's own limits.
const int kMaxSoloBackupBlobBytes = 50 * 1024 * 1024;
const int kMaxSoloBackupHeaderBytes = 128 * 1024 * 1024;

int _maxBlobLineBytes(int maxBlobBytes) => ((maxBlobBytes + 2) ~/ 3) * 4 + 4096;

bool get _isPosix => !kIsWeb && !Platform.isWindows;

final Random _nonceRandom = Random();
var _nonceSequence = 0;

String _uniqueToken() {
  final micros = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final seq = (_nonceSequence++).toRadixString(36);
  final random = _nonceRandom.nextInt(1 << 32).toRadixString(36);
  return '$micros-$seq-$random';
}

bool _chmodSync(String path, String mode) {
  if (!_isPosix) return true;
  try {
    final r = Process.runSync('chmod', [mode, path]);
    return r.exitCode == 0;
  } on Object {
    return false;
  }
}

/// Creates [dir] (and any missing parents) with mode 0700 from the instant it
/// exists on POSIX, and tightens an existing directory to 0700. Uses a private
/// umask so a watcher never sees the folder group/other-readable.
void _preparePrivateDirectory(Directory dir) {
  if (!_isPosix) {
    dir.createSync(recursive: true);
    return;
  }
  final r = Process.runSync('sh', ['-c', r'umask 077 && mkdir -p -- "$1"', 'dearth-private-dir', dir.path]);
  if (r.exitCode != 0 || !_chmodSync(dir.path, '700')) {
    throw FileSystemException('Could not protect the backup folder', dir.path);
  }
}

/// Creates an empty [file] at mode 0600 from the first moment it exists on
/// POSIX (exclusive create), so there is no permissive window before any
/// family data or picture bytes are written. Returns false when [file] already
/// exists.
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

Future<void> _deleteBestEffort(FileSystemEntity entity) async {
  try {
    await entity.delete(recursive: true);
  } on Object {
    // Already gone or not removable: cleanup must not hide the real failure.
  }
}

/// Where backups are written: the device's Downloads folder when it has one
/// (visible in Files on Android, Finder on macOS, …), else the app documents
/// folder, in a `Dearth Backups` subfolder that `erase()` never deletes.
Future<Directory> soloBackupDirectory() async {
  Directory? base;
  try {
    base = await getDownloadsDirectory();
  } on Object {
    base = null;
  }
  base ??= await getApplicationDocumentsDirectory();
  final dir = Directory(p.join(base.path, 'Dearth Backups'));
  _preparePrivateDirectory(dir);
  return dir;
}

/// The backups in [directory] (default [soloBackupDirectory]), newest first.
Future<List<File>> listSoloBackups({Directory? directory}) async {
  final dir = directory ?? await soloBackupDirectory();
  if (!dir.existsSync()) return const [];
  return dir
      .listSync()
      .whereType<File>()
      .where((f) {
        final n = p.basename(f.path);
        return n.startsWith('dearth-solo-backup-') && n.endsWith('.jsonl');
      })
      .toList()
    ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
}

/// Creates the `.part` file empty at mode 0600 from the instant it exists and
/// before any family data or picture bytes are written, so a watcher on the
/// backups folder never sees a readable partial plaintext backup.
File _createPrivatePart(Directory dir, String stamp) {
  _preparePrivateDirectory(dir);
  for (var attempt = 0; attempt < 8; attempt++) {
    final part = File(p.join(dir.path, 'dearth-solo-backup-$stamp-${_uniqueToken()}.jsonl.part'));
    if (!_createPrivateEmptyFile(part)) continue;
    return part;
  }
  throw StateError('Could not create a temporary backup file');
}

/// Picks a final backup name no other export uses, reserving it with a `.lock`
/// sibling so two exports in the same second cannot overwrite each other.
Future<({File file, File lock})> _reserveFinalName(Directory dir, String stamp) async {
  for (var i = 1; i <= 10000; i++) {
    final name = i == 1 ? 'dearth-solo-backup-$stamp.jsonl' : 'dearth-solo-backup-$stamp-$i.jsonl';
    final candidate = File(p.join(dir.path, name));
    if (await candidate.exists()) continue;
    final lock = File('${candidate.path}.lock');
    try {
      await lock.create(exclusive: true);
    } on FileSystemException {
      continue;
    }
    if (await candidate.exists()) {
      await _deleteBestEffort(lock);
      continue;
    }
    return (file: candidate, lock: lock);
  }
  throw StateError('Could not choose a unique backup file name');
}

/// Exports the Solo Hub's household + blobs to a backup file (OPS-9).
/// `profiles.pin_hash` is removed (both the value and its field clock): a
/// plaintext backup file must not be an offline PIN-cracking target; grown-ups
/// set a new PIN after restoring.
Future<File> exportSoloBackup(HubApi api, {DateTime? now, Directory? directory}) async {
  final dir = directory ?? await soloBackupDirectory();
  // Always tighten the destination, even when a caller supplied it: the
  // private `.part` contract depends on the folder not exposing partial files.
  _preparePrivateDirectory(dir);
  final created = now ?? DateTime.now();
  final stamp = created.toUtc().toIso8601String().split('.').first.replaceAll(':', '-');
  final part = _createPrivatePart(dir, stamp);
  File? lock;
  IOSink? sink;
  var closed = false;
  var renamed = false;
  try {
    final exportedRaw = Map<String, Object?>.from(await api.exportHousehold());
    final blobs = [
      for (final b in exportedRaw.remove('blobs') as List<Object?>? ?? const <Object?>[])
        if (b is Map<String, Object?> && b['sha'] is String) b,
    ];
    final exported = _stripProfilePins(exportedRaw);
    final writer = part.openWrite();
    sink = writer;
    writer.writeln(jsonEncode({
      'format': kSoloBackupFormat,
      'version': kSoloBackupVersion,
      'createdMs': created.millisecondsSinceEpoch,
      'export': exported,
    }));
    await writer.flush();
    for (final b in blobs) {
      final sha = b['sha']! as String;
      if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(sha)) throw const FormatException('The Hub returned a bad picture reference');
      final mime = safeBlobMime(b['mime'] is String ? b['mime']! as String : null);
      final origin = b['origin'] is String ? b['origin']! as String : null;
      writer.write('{"sha":${jsonEncode(sha)},"mime":${jsonEncode(mime)},"origin":${jsonEncode(origin)},"data":"');
      await _writeBase64(writer, await api.blobStream(sha), maxBytes: kMaxSoloBackupBlobBytes);
      writer.writeln('"}');
      await writer.flush();
    }
    await writer.flush();
    await writer.close();
    closed = true;
    sink = null;
    final reserved = await _reserveFinalName(dir, stamp);
    lock = reserved.lock;
    final out = await part.rename(reserved.file.path);
    renamed = true;
    await _deleteBestEffort(lock);
    lock = null;
    return out;
  } finally {
    final activeSink = sink;
    if (activeSink != null && !closed) unawaitedClose(activeSink);
    if (!renamed) await _deleteBestEffort(part);
    if (lock != null) await _deleteBestEffort(lock);
  }
}

Map<String, Object?> _stripProfilePins(Map<String, Object?> export) {
  final out = Map<String, Object?>.from(export);
  final tables = out['tables'];
  if (tables is! Map) return out;
  final stripped = <String, Object?>{};
  tables.forEach((table, rows) {
    if (table is! String) return;
    if (table != 'profiles' || rows is! List) {
      stripped[table] = rows;
      return;
    }
    stripped[table] = [
      for (final raw in rows)
        if (raw is Map) _withoutPinHash(raw.cast<Object?, Object?>()) else raw,
    ];
  });
  out['tables'] = stripped;
  return out;
}

Map<String, Object?> _withoutPinHash(Map<Object?, Object?> raw) {
  final row = <String, Object?>{};
  raw.forEach((k, v) {
    if (k is String && k != 'pin_hash') row[k] = v;
  });
  final clock = row['sync_clock'];
  if (clock is String && clock.contains('pin_hash')) {
    try {
      final decoded = jsonDecode(clock);
      if (decoded is Map) {
        final map = <String, Object?>{};
        decoded.forEach((k, v) {
          if (k is String && k != 'pin_hash') map[k] = v;
        });
        row['sync_clock'] = jsonEncode(map);
      }
    } on FormatException {
      // Leave a malformed clock as-is; the Hub validates clocks on restore.
    }
  }
  return row;
}

const int _base64BlockBytes = 48 * 1024;
const int _flushEveryBytes = 256 * 1024;

/// Streams a blob as base64 into [sink] without holding the whole picture in
/// memory. Encodes in bounded blocks (keeping the UI isolate responsive) and
/// flushes periodically so the file sink cannot buffer the backup in RAM.
/// Enforces [maxBytes].
Future<void> _writeBase64(IOSink sink, Stream<List<int>> stream, {required int maxBytes}) async {
  final pending = <int>[];
  var total = 0;
  var sinceFlush = 0;
  await for (final chunk in stream) {
    total += chunk.length;
    if (total > maxBytes) throw const FormatException('A picture is too large to back up');
    if (chunk.isEmpty) continue;
    var start = 0;
    while (start < chunk.length) {
      final space = _base64BlockBytes + 2 - pending.length;
      final remaining = chunk.length - start;
      final take = remaining < space ? remaining : space;
      pending.addAll(chunk.getRange(start, start + take));
      start += take;
      if (pending.length >= _base64BlockBytes) {
        final usable = pending.length - pending.length % 3;
        sink.write(base64Encode(pending.sublist(0, usable)));
        sinceFlush += usable;
        final rest = pending.sublist(usable);
        pending
          ..clear()
          ..addAll(rest);
        if (sinceFlush >= _flushEveryBytes) {
          await sink.flush();
          sinceFlush = 0;
        }
      }
    }
  }
  if (pending.isNotEmpty) {
    sink.write(base64Encode(pending));
    sinceFlush += pending.length;
    pending.clear();
  }
  if (sinceFlush > 0) await sink.flush();
}

void unawaitedClose(IOSink sink) {
  try {
    sink.close().ignore();
  } on Object {
    // already closed or broken pipe
  }
}

/// Restores a backup file into this Hub (OPS-9): validate the whole file and
/// make sure every referenced picture is in the backup or already on the Hub,
/// upload only missing pictures, then import the rows in restore mode (keeping
/// the backup's per-field clocks and replacing fresh Solo seed rows).
///
/// The scan, base64 decode and SHA-256 check run in a background isolate and
/// stage each validated picture once, so the UI isolate neither blocks nor
/// decodes/hashes every picture a second time.
Future<({int ops, int blobs})> importSoloBackup(
  HubApi api,
  File file, {
  int maxBlobBytes = kMaxSoloBackupBlobBytes,
  int maxHeaderBytes = kMaxSoloBackupHeaderBytes,
  Future<void> Function()? onBeforeImport,
}) async {
  final raw = await compute(
    _scanBackupIsolate,
    {'path': file.path, 'maxBlobBytes': maxBlobBytes, 'maxHeaderBytes': maxHeaderBytes},
    debugLabel: 'solo-backup-scan',
  );
  final error = raw['error'];
  if (error == 'format') throw FormatException('${raw['message']}');
  if (error != null) throw StateError('${raw['message']}');
  final stagingDir = raw['stagingDir'] as String?;
  try {
    final rawExport = raw['export'];
    if (rawExport is! Map) throw StateError('The backup scan returned no family data');
    final export = Map<String, Object?>.from(rawExport);
    final rawBlobs = raw['blobs']! as List<Object?>;
    final blobs = <String, _BackupBlob>{};
    for (final rawBlob in rawBlobs) {
      if (rawBlob is! Map<String, Object?>) throw const FormatException('A picture in the backup is damaged');
      final sha = rawBlob['sha']! as String;
      blobs[sha] = _BackupBlob(
        sha: sha,
        mime: rawBlob['mime']! as String,
        origin: rawBlob['origin'] as String?,
        stagedPath: rawBlob['path']! as String,
      );
    }
    final provided = blobs.keys.toSet();
    final referenced = _referencedBlobShas(export);
    final notProvided = [for (final sha in referenced) if (!provided.contains(sha)) sha];
    if (notProvided.isNotEmpty) {
      final missing = (await api.missingBlobs(notProvided)).toSet();
      if (missing.isNotEmpty) {
        throw FormatException('The backup is missing ${missing.length} picture(s) the family needs');
      }
    }
    final missingProvided = provided.isEmpty ? <String>{} : (await api.missingBlobs(provided.toList())).toSet();
    var count = 0;
    if (missingProvided.isNotEmpty) {
      for (final entry in blobs.entries) {
        if (!missingProvided.contains(entry.key)) continue;
        final meta = entry.value;
        final bytes = await File(meta.stagedPath).readAsBytes();
        await api.putBlob(meta.sha, bytes, mime: meta.mime, origin: meta.origin);
        count++;
      }
    }
    if (referenced.isNotEmpty) {
      final stillMissing = await api.missingBlobs(referenced.toList());
      if (stillMissing.isNotEmpty) {
        throw StateError('The Hub is missing ${stillMissing.length} picture(s) after restoring the backup');
      }
    }
    // The caller arms fail-closed state (e.g. a required PIN reset) here, after
    // local validation and blob preflight, immediately before the irreversible
    // Hub import. Errors before this hook never touched the household.
    if (onBeforeImport != null) await onBeforeImport();
    final ops = await api.importHousehold(export, restore: true);
    return (ops: ops, blobs: count);
  } finally {
    if (stagingDir != null) await _deleteBestEffort(Directory(stagingDir));
  }
}

Uint8List _decodeBackupBlob(Object? data, {required String sha, required int maxBlobBytes}) {
  if (data is! String || data.isEmpty) throw const FormatException('A picture in the backup is damaged');
  final maxB64 = ((maxBlobBytes + 2) ~/ 3) * 4;
  if (data.length > maxB64) throw const FormatException('A picture in the backup is too large');
  final Uint8List bytes;
  try {
    bytes = base64Decode(data);
  } on FormatException {
    throw const FormatException('A picture in the backup is damaged');
  }
  if (bytes.length > maxBlobBytes) throw const FormatException('A picture in the backup is too large');
  if (crypto.sha256.convert(bytes).toString() != sha) throw const FormatException('A picture in the backup is damaged');
  return bytes;
}

/// Isolate entry point for [importSoloBackup]: validates every line, decodes
/// and hashes each picture once, and stages the bytes for upload.
Future<Map<String, Object?>> _scanBackupIsolate(Map<String, Object?> args) async {
  final path = args['path']! as String;
  final maxBlobBytes = args['maxBlobBytes']! as int;
  final maxHeaderBytes = args['maxHeaderBytes']! as int;
  try {
    final type = await FileSystemEntity.type(path);
    if (type != FileSystemEntityType.file) throw const FormatException('Not a Dearth backup file');
    final scan = await _scanSoloBackup(
      File(path),
      maxBlobBytes: maxBlobBytes,
      maxHeaderBytes: maxHeaderBytes,
      createStaging: () async {
        final dir = await Directory.systemTemp.createTemp('dearth-solo-restore-');
        _preparePrivateDirectory(dir);
        return dir;
      },
    );
    return {'export': scan.export, 'blobs': scan.blobs, 'stagingDir': scan.stagingDir};
  } on FormatException catch (e) {
    return {'error': 'format', 'message': e.message};
  } on Object catch (e) {
    return {'error': 'other', 'message': '$e'};
  }
}

Future<({Map<String, Object?> export, List<Map<String, Object?>> blobs, String? stagingDir})> _scanSoloBackup(
  File file, {
  required int maxBlobBytes,
  required int maxHeaderBytes,
  required Future<Directory> Function() createStaging,
}) async {
  Directory? staging;
  try {
    Map<String, Object?>? export;
    final blobs = <Map<String, Object?>>[];
    final seen = <String>{};
    final lineCap = _maxBlobLineBytes(maxBlobBytes);
    final maxB64 = ((maxBlobBytes + 2) ~/ 3) * 4;
    var headerSeen = false;
    await for (final line in _boundedLines(file.openRead(), maxLineBytes: lineCap, firstLineMaxBytes: maxHeaderBytes)) {
      if (line.trim().isEmpty) continue;
      final Object? decoded;
      try {
        decoded = jsonDecode(line);
      } on FormatException {
        throw const FormatException('Not a Dearth backup file');
      }
      if (decoded is! Map) throw const FormatException('Not a Dearth backup file');
      final map = Map<String, Object?>.from(decoded);
      if (!headerSeen) {
        headerSeen = true;
        if (map['format'] != kSoloBackupFormat || map['version'] != kSoloBackupVersion) {
          throw const FormatException('Not a Dearth backup file (or a newer version)');
        }
        final e = map['export'];
        if (e is! Map) throw const FormatException('The backup has no family data');
        export = Map<String, Object?>.from(e);
        // Validate the header shape before any blob preflight or import hook:
        // a missing/empty export must never become an empty restore that wipes
        // a fresh Solo setup's seed rows (finding 8).
        final schema = export['schema'];
        if (schema is! num) throw const FormatException('The backup has no schema version');
        final tables = export['tables'];
        if (tables is! Map) throw const FormatException('The backup has no family tables');
        var hasRows = false;
        for (final entry in tables.entries) {
          final table = entry.key;
          final rows = entry.value;
          if (table is! String || !kSyncTables.containsKey(table)) continue;
          if (rows is! List) throw const FormatException('The backup has damaged family data');
          for (final row in rows) {
            if (row is Map && row['id'] is String) hasRows = true;
          }
        }
        if (!hasRows) throw const FormatException('The backup has no family rows');
        continue;
      }
      final sha = map['sha'];
      final data = map['data'];
      if (sha is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha) || data is! String) {
        throw const FormatException('A picture in the backup is damaged');
      }
      if (data.length > maxB64) throw const FormatException('A picture in the backup is too large');
      if (!seen.add(sha)) throw const FormatException('A picture in the backup is listed twice');
      final mime = map['mime'];
      if (mime is! String && mime != null) throw const FormatException('A picture in the backup is damaged');
      final origin = map['origin'];
      if (origin is! String && origin != null) throw const FormatException('A picture in the backup is damaged');
      // Validate every picture line now (bounded memory, one line at a time),
      // so a damaged backup is refused before any upload/import begins. The
      // validated bytes are staged here and reused for the upload pass.
      final bytes = _decodeBackupBlob(data, sha: sha, maxBlobBytes: maxBlobBytes);
      final dir = staging ??= await createStaging();
      final staged = File(p.join(dir.path, sha));
      if (!_createPrivateEmptyFile(staged)) throw StateError('Could not protect a staged picture');
      await staged.writeAsBytes(bytes);
      blobs.add({
        'sha': sha,
        'mime': safeBlobMime(mime as String?),
        'origin': origin as String?,
        'path': staged.path,
      });
    }
    if (export == null) throw const FormatException('The backup file is empty');
    return (export: export, blobs: blobs, stagingDir: staging?.path);
  } on Object {
    final dir = staging;
    if (dir != null) await _deleteBestEffort(dir);
    rethrow;
  }
}

/// Splits a byte stream into UTF-8 lines with a hard per-line byte cap, so a
/// crafted backup line cannot allocate unbounded memory.
Stream<String> _boundedLines(Stream<List<int>> bytes, {required int maxLineBytes, required int firstLineMaxBytes}) async* {
  final builder = BytesBuilder(copy: false);
  var limit = firstLineMaxBytes;
  var first = true;

  await for (final chunk in bytes) {
    var start = 0;
    while (start < chunk.length) {
      final nl = chunk.indexOf(10, start);
      if (nl < 0) {
        final rest = chunk.length - start;
        if (builder.length + rest > limit) throw const FormatException('A line in the backup is too large');
        builder.add(chunk.sublist(start));
        break;
      }
      final partLen = nl - start;
      if (builder.length + partLen > limit) throw const FormatException('A line in the backup is too large');
      if (partLen > 0) builder.add(chunk.sublist(start, nl));
      var line = builder.takeBytes();
      if (line.isNotEmpty && line.last == 13) line = line.sublist(0, line.length - 1);
      yield utf8.decode(line);
      if (first) {
        first = false;
        limit = maxLineBytes;
      }
      start = nl + 1;
    }
  }
  if (builder.length > 0) {
    var line = builder.takeBytes();
    if (line.isNotEmpty && line.last == 13) line = line.sublist(0, line.length - 1);
    yield utf8.decode(line);
  }
}

class _BackupBlob {
  const _BackupBlob({required this.sha, required this.mime, this.origin, required this.stagedPath});
  final String sha;
  final String mime;
  final String? origin;
  final String stagedPath;
}

/// Every blob sha referenced by the backup's exported rows (same reference
/// rules as the Hub's garbage-collection scan).
Set<String> _referencedBlobShas(Map<String, Object?> export) {
  final refs = <String>{};
  final tables = export['tables'];
  if (tables is! Map) return refs;
  Iterable<Map<Object?, Object?>> rows(String table) sync* {
    final raw = tables[table];
    if (raw is! List) return;
    for (final r in raw) {
      if (r is Map) yield r.cast<Object?, Object?>();
    }
  }

  bool truthy(Object? v) => v == true || v == 1 || (v is num && v != 0) || v == 'true' || v == '1';
  bool deleted(Map<Object?, Object?> row) => truthy(row['deleted']);
  void column(String table, String col, {bool live = false}) {
    for (final row in rows(table)) {
      if (live && deleted(row)) continue;
      final raw = row[col];
      if (raw is! String) continue;
      final sha = blobSha(raw);
      if (sha != null) refs.add(sha);
    }
  }

  column('photo_items', 'blob_ref', live: true);
  column('photo_items', 'thumb_blob', live: true);
  column('profiles', 'avatar_blob');
  column('recipes', 'image_blob');
  column('chores', 'photo_blob');
  column('chores', 'voice_blob');
  column('notes', 'blob_ref');
  column('artworks', 'blob_ref');
  column('music_tiles', 'art_blob');
  column('routines', 'cover_blob');
  for (final row in rows('music_tiles')) {
    if (row['source'] != 'file' || row['ref'] is! String) continue;
    final sha = blobSha(row['ref']! as String);
    if (sha != null) refs.add(sha);
  }
  for (final row in rows('routines')) {
    final steps = row['steps'];
    if (steps is! String) continue;
    for (final s in decodeSteps(steps)) {
      final sha = blobSha(s.voiceBlob);
      if (sha != null) refs.add(sha);
    }
  }
  return refs;
}
