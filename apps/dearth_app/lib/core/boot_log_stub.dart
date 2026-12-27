import 'package:drift/wasm.dart';

/// Platform override for tests; unused on the web (where storage is in the
/// browser and the reset path clears IndexedDB/OPFS instead).
String? bootDirOverride;

Future<void> recordBootError(String text) async {}
Future<void> clearBootError() async {}
Future<String?> lastBootError() async => null;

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
