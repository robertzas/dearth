import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_core/dearth_core.dart';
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
  await dir.create(recursive: true);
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

/// Exports the Solo Hub's household + blobs to a backup file (OPS-9).
/// `profiles.pin_hash` is removed (both the value and its field clock): a
/// plaintext backup file must not be an offline PIN-cracking target; grown-ups
/// set a new PIN after restoring.
Future<File> exportSoloBackup(HubApi api, {DateTime? now, Directory? directory}) async {
  final dir = directory ?? await soloBackupDirectory();
  await dir.create(recursive: true);
  final exportedRaw = Map<String, Object?>.from(await api.exportHousehold());
  final blobs = [
    for (final b in exportedRaw.remove('blobs') as List? ?? const [])
      if (b is Map<String, Object?> && b['sha'] is String) b,
  ];
  final exported = _stripProfilePins(exportedRaw);
  final stamp = (now ?? DateTime.now()).toUtc().toIso8601String().split('.').first.replaceAll(':', '-');
  final file = File(p.join(dir.path, 'dearth-solo-backup-$stamp.jsonl'));
  final part = File('${file.path}.part');
  final sink = part.openWrite();
  var closed = false;
  var renamed = false;
  try {
    sink.writeln(jsonEncode({'format': kSoloBackupFormat, 'version': kSoloBackupVersion, 'createdMs': (now ?? DateTime.now()).millisecondsSinceEpoch, 'export': exported}));
    for (final b in blobs) {
      final sha = b['sha']! as String;
      if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(sha)) throw const FormatException('The Hub returned a bad picture reference');
      final mime = safeBlobMime(b['mime'] as String?);
      final origin = b['origin'] is String ? b['origin']! as String : null;
      sink.write('{"sha":${jsonEncode(sha)},"mime":${jsonEncode(mime)},"origin":${jsonEncode(origin)},"data":"');
      await _writeBase64(sink, await api.blobStream(sha), maxBytes: kMaxSoloBackupBlobBytes);
      sink.writeln('"}');
    }
    await sink.flush();
    await sink.close();
    closed = true;
    if (!Platform.isWindows) {
      final r = Process.runSync('chmod', ['600', part.path]);
      if (r.exitCode != 0) throw StateError('Could not restrict the backup file permissions');
    }
    final out = await part.rename(file.path);
    renamed = true;
    return out;
  } finally {
    if (!closed) unawaitedClose(sink);
    if (!renamed && part.existsSync()) part.deleteSync();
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

/// Streams a blob as base64 into [sink] without holding the whole picture in
/// memory. Enforces [maxBytes].
Future<void> _writeBase64(IOSink sink, Stream<List<int>> stream, {required int maxBytes}) async {
  var carry = const <int>[];
  var total = 0;
  await for (final chunk in stream) {
    total += chunk.length;
    if (total > maxBytes) throw const FormatException('A picture is too large to back up');
    if (chunk.isEmpty) continue;
    final combined = carry.isEmpty ? chunk : <int>[...carry, ...chunk];
    final usable = combined.length - combined.length % 3;
    if (usable > 0) sink.write(base64Encode(combined.sublist(0, usable)));
    carry = usable == combined.length ? const <int>[] : combined.sublist(usable);
  }
  if (carry.isNotEmpty) sink.write(base64Encode(carry));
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
Future<({int ops, int blobs})> importSoloBackup(
  HubApi api,
  File file, {
  int maxBlobBytes = kMaxSoloBackupBlobBytes,
  int maxHeaderBytes = kMaxSoloBackupHeaderBytes,
}) async {
  final scan = await _scanSoloBackup(file, maxBlobBytes: maxBlobBytes, maxHeaderBytes: maxHeaderBytes);
  final provided = scan.blobs.keys.toSet();
  final referenced = _referencedBlobShas(scan.export);
  final notProvided = [for (final sha in referenced) if (!provided.contains(sha)) sha];
  if (notProvided.isNotEmpty) {
    final missing = (await api.missingBlobs(notProvided)).toSet();
    if (missing.isNotEmpty) {
      throw FormatException('The backup is missing ${missing.length} picture(s) the family needs');
    }
  }
  final missingProvided = provided.isEmpty ? <String>{} : (await api.missingBlobs(provided.toList())).toSet();
  var blobs = 0;
  if (missingProvided.isNotEmpty) {
    var headerSeen = false;
    await for (final line in _boundedLines(
      file.openRead(),
      maxLineBytes: _maxBlobLineBytes(maxBlobBytes),
      firstLineMaxBytes: maxHeaderBytes,
    )) {
      if (line.trim().isEmpty) continue;
      if (!headerSeen) {
        headerSeen = true;
        continue;
      }
      final Object? j;
      try {
        j = jsonDecode(line);
      } on FormatException {
        throw const FormatException('A picture in the backup is damaged');
      }
      if (j is! Map) throw const FormatException('A picture in the backup is damaged');
      final sha = j['sha'];
      if (sha is! String || !missingProvided.contains(sha)) continue;
      final meta = scan.blobs[sha]!;
      final bytes = _decodeBackupBlob(j['data'], sha: sha, maxBlobBytes: maxBlobBytes);
      await api.putBlob(sha, bytes, mime: meta.mime, origin: meta.origin);
      blobs++;
    }
  }
  if (referenced.isNotEmpty) {
    final stillMissing = await api.missingBlobs(referenced.toList());
    if (stillMissing.isNotEmpty) {
      throw StateError('The Hub is missing ${stillMissing.length} picture(s) after restoring the backup');
    }
  }
  final ops = await api.importHousehold(scan.export, restore: true);
  return (ops: ops, blobs: blobs);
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

Future<({Map<String, Object?> export, Map<String, _BackupBlob> blobs})> _scanSoloBackup(
  File file, {
  required int maxBlobBytes,
  required int maxHeaderBytes,
}) async {
  Map<String, Object?>? export;
  final blobs = <String, _BackupBlob>{};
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
    final map = decoded.cast<String, Object?>();
    if (!headerSeen) {
      headerSeen = true;
      if (map['format'] != kSoloBackupFormat || map['version'] != kSoloBackupVersion) {
        throw const FormatException('Not a Dearth backup file (or a newer version)');
      }
      final e = map['export'];
      if (e is! Map) throw const FormatException('The backup has no family data');
      export = e.cast<String, Object?>();
      continue;
    }
    final sha = map['sha'];
    final data = map['data'];
    if (sha is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha) || data is! String) {
      throw const FormatException('A picture in the backup is damaged');
    }
    if (data.length > maxB64) throw const FormatException('A picture in the backup is too large');
    if (blobs.containsKey(sha)) throw const FormatException('A picture in the backup is listed twice');
    final mime = map['mime'];
    if (mime is! String && mime != null) throw const FormatException('A picture in the backup is damaged');
    final origin = map['origin'];
    if (origin is! String && origin != null) throw const FormatException('A picture in the backup is damaged');
    // Validate every picture line now (bounded memory, one line at a time),
    // so a damaged backup is refused before any upload/import begins.
    _decodeBackupBlob(data, sha: sha, maxBlobBytes: maxBlobBytes);
    blobs[sha] = _BackupBlob(sha: sha, mime: safeBlobMime(mime as String?), origin: origin as String?);
  }
  if (export == null) throw const FormatException('The backup file is empty');
  return (export: export, blobs: blobs);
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
  const _BackupBlob({required this.sha, required this.mime, this.origin});
  final String sha;
  final String mime;
  final String? origin;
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
