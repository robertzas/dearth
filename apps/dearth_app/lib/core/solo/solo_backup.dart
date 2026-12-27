import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../sync/hub_api.dart';

/// A user-accessible backup file for a Solo household (OPS-9): one header line
/// with the export's rows, then one line per referenced blob (base64). Written
/// under a `.part` name and renamed when complete.
const String kSoloBackupFormat = 'dearth-solo-backup';
const int kSoloBackupVersion = 1;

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
Future<File> exportSoloBackup(HubApi api, {DateTime? now, Directory? directory}) async {
  final dir = directory ?? await soloBackupDirectory();
  await dir.create(recursive: true);
  final exported = Map<String, Object?>.from(await api.exportHousehold());
  final blobs = [
    for (final b in exported.remove('blobs') as List? ?? const [])
      if (b is Map<String, Object?> && b['sha'] is String) b,
  ];
  final stamp = (now ?? DateTime.now()).toUtc().toIso8601String().split('.').first.replaceAll(':', '-');
  final file = File(p.join(dir.path, 'dearth-solo-backup-$stamp.jsonl'));
  final part = File('${file.path}.part');
  final sink = part.openWrite();
  var closed = false;
  try {
    sink.writeln(jsonEncode({'format': kSoloBackupFormat, 'version': kSoloBackupVersion, 'createdMs': (now ?? DateTime.now()).millisecondsSinceEpoch, 'export': exported}));
    for (final b in blobs) {
      final sha = b['sha']! as String;
      final bytes = await api.blobBytes(sha);
      sink.writeln(jsonEncode({'sha': sha, 'mime': b['mime'], 'origin': b['origin'], 'data': base64Encode(bytes)}));
    }
    await sink.flush();
    await sink.close();
    closed = true;
    return await part.rename(file.path);
  } finally {
    if (!closed) unawaitedClose(sink);
    if (!closed && part.existsSync()) part.deleteSync();
  }
}

void unawaitedClose(IOSink sink) {
  try {
    sink.close().ignore();
  } on Object {
    // already closed or broken pipe
  }
}

/// Restores a backup file into this Hub: blobs first (so rows never point at
/// missing pictures), then the rows' merge through `/api/admin/import`.
Future<({int ops, int blobs})> importSoloBackup(HubApi api, File file) async {
  Map<String, Object?>? export;
  var blobs = 0;
  await for (final line in file.openRead().transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.trim().isEmpty) continue;
    final j = jsonDecode(line);
    if (j is! Map<String, Object?>) throw const FormatException('Not a Dearth backup file');
    if (export == null) {
      if (j['format'] != kSoloBackupFormat || j['version'] != kSoloBackupVersion) {
        throw const FormatException('Not a Dearth backup file (or a newer version)');
      }
      final e = j['export'];
      if (e is! Map<String, Object?>) throw const FormatException('The backup has no family data');
      export = e;
      continue;
    }
    final sha = j['sha'];
    final data = j['data'];
    if (sha is! String || data is! String) throw const FormatException('A picture in the backup is damaged');
    await api.putBlob(sha, base64Decode(data), mime: j['mime'] as String? ?? 'application/octet-stream', origin: j['origin'] as String?);
    blobs++;
  }
  if (export == null) throw const FormatException('The backup file is empty');
  final ops = await api.importHousehold(export);
  return (ops: ops, blobs: blobs);
}
