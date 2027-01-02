import 'package:drift/wasm.dart';
import 'package:web/web.dart' as web;

/// Platform override for tests; unused on the web (where storage is in the
/// browser and the reset path clears IndexedDB/OPFS instead).
String? bootDirOverride;

/// Bounded diagnostic fallback in localStorage so the OPS-5 recovery screen can
/// show the previous failure in the PWA even when SQLite/OPFS is unusable.
const _bootErrorKey = 'dearth.lastBootError';
const _bootErrorLimit = 4000;

Future<void> recordBootError(String text) async {
  try {
    final bounded = text.length > _bootErrorLimit ? text.substring(0, _bootErrorLimit) : text;
    web.window.localStorage.setItem(_bootErrorKey, bounded);
  } on Object {
    // localStorage may be unavailable (private mode, quota, disabled).
  }
}

Future<void> clearBootError() async {
  try {
    web.window.localStorage.removeItem(_bootErrorKey);
  } on Object {
    // ignore
  }
}

Future<String?> lastBootError() async {
  try {
    return web.window.localStorage.getItem(_bootErrorKey);
  } on Object {
    return null;
  }
}

/// Best-effort delete of the browser's drift database (IndexedDB or OPFS)
/// before the reset boot opens a fresh one (OPS-5), using drift's own worker
/// protocol so both storage backends are cleared where the browser supports it.
Future<void> resetLocalDatabase() async {
  try {
    final probe = await WasmDatabase.probe(
      sqlite3Uri: Uri.parse('sqlite3.wasm'),
      driftWorkerUri: Uri.parse('drift_worker.js'),
      databaseName: 'dearth',
    );
    for (final database in probe.existingDatabases) {
      if (database.$2 == 'dearth') await probe.deleteDatabase(database);
    }
  } on Object {
    // Older workers or blocked storage: the caller falls back to wiping the
    // tables once the database opens.
  }
}
