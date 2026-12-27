import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Tests point boot logging and the reset wipe at a temp folder so they never
/// touch the real app documents/support directories.
String? bootDirOverride;

Future<String> _supportDir() async => bootDirOverride ?? (await getApplicationSupportDirectory()).path;
Future<String> _documentsDir() async => bootDirOverride ?? (await getApplicationDocumentsDirectory()).path;

Future<File> _file() async => File(p.join(await _supportDir(), 'last_boot_error.txt'));

Future<void> recordBootError(String text) async {
  try {
    await (await _file()).writeAsString(text.length > 4000 ? text.substring(0, 4000) : text);
  } on Object {
    // Storage itself may be the problem; nothing else to do.
  }
}

Future<void> clearBootError() async {
  try {
    final f = await _file();
    if (f.existsSync()) await f.delete();
  } on Object {
    // ignore
  }
}

Future<String?> lastBootError() async {
  try {
    final f = await _file();
    return f.existsSync() ? await f.readAsString() : null;
  } on Object {
    return null;
  }
}

/// Deletes the local replica files (SQLite plus its WAL/SHM/journal) so the
/// reset boot can open a fresh database even when the old file is corrupt or a
/// migration failed (OPS-5). Must run before `openDeviceDb()`: the failed
/// database cannot be opened to wipe its tables.
Future<void> resetLocalDatabase() async {
  final dir = await _documentsDir();
  for (final suffix in const ['', '-wal', '-shm', '-journal']) {
    final f = File(p.join(dir, 'dearth.sqlite$suffix'));
    if (await f.exists()) await f.delete();
  }
}
