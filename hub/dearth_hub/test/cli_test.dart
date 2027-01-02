import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _secretKey = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

HubConfig _config(String dataDir, {int port = 0}) => HubConfig(
      dataDir: dataDir,
      secretKey: _secretKey,
      port: port,
      host: '127.0.0.1',
      fakeProviders: true,
      adminPassword: 'test-admin',
      jobsEnabled: false,
      useVips: false,
    );

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

Future<ProcessResult> _cli(List<String> args, {required String dataDir, required int port}) async {
  // Give the child its own temp directory: concurrent dart test files can
  // remove/rotate the runner's native-asset extraction dir while the child
  // starts, which otherwise surfaces as a missing libsqlite3.so.
  final tmp = await Directory.systemTemp.createTemp('dearth-cli-tmp-');
  try {
    final env = {
      ...Platform.environment,
      'TMPDIR': tmp.path,
      'TMP': tmp.path,
      'TEMP': tmp.path,
      'DEARTH_DATA_DIR': dataDir,
      'DEARTH_SECRET_KEY': _secretKey,
      'DEARTH_PORT': '$port',
      'DEARTH_HOST': '127.0.0.1',
      'DEARTH_ADMIN_PASSWORD': 'test-admin',
      'DEARTH_FAKE_PROVIDERS': '1',
      'DEARTH_DISABLE_JOBS': '1',
    };
    for (var attempt = 0; attempt < 3; attempt++) {
      final result = await Process.run(Platform.resolvedExecutable, ['bin/dearth_hub.dart', ...args], workingDirectory: Directory.current.path, environment: env);
      // Dart's JIT native-asset extraction can race with the test runner's
      // own temp cleanup when several suites run in parallel; the child never
      // reaches argv handling in that case, so retry the spawn.
      final err = '${result.stderr}';
      if (result.exitCode != 0 && err.contains("Couldn't resolve native function 'sqlite3_initialize'")) continue;
      return result;
    }
    // Unreachable in practice; return the last result shape for type safety.
    return await Process.run(Platform.resolvedExecutable, ['bin/dearth_hub.dart', ...args], workingDirectory: Directory.current.path, environment: env);
  } finally {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('dearth-cli-test'));
  tearDown(() => dir.delete(recursive: true));

  test('CLI: an unknown command exits 2 with usage instead of starting serve', () async {
    final data = p.join(dir.path, 'data');
    final result = await _cli(['frobnicate'], dataDir: data, port: await _freePort());
    expect(result.exitCode, 2, reason: '${result.stdout}\n${result.stderr}');
    expect('${result.stderr}', allOf(contains('Unknown command'), contains('serve')));
    expect(Directory(data).existsSync(), isFalse, reason: 'no configuration or data side effects');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('CLI: approve preserves the pending role and admin unless explicitly overridden', () async {
    final data = p.join(dir.path, 'data');
    final hub = await DearthHub.start(_config(data));
    final start = await http.post(
      Uri.parse('http://127.0.0.1:${hub.port}/api/pair/start'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({'name': 'Kid display', 'platform': 'test', 'role': DeviceRole.kidRoom}),
    );
    expect(start.statusCode, 200, reason: start.body);
    final pairing = jsonDecode(start.body) as Map<String, Object?>;
    final pairingId = pairing['pairingId']! as String;
    final code = pairing['code']! as String;
    await hub.db.customStatement('UPDATE pairings SET admin = 1 WHERE id = ?', [pairingId]);
    await hub.stop();

    final result = await _cli(['approve', code], dataDir: data, port: await _freePort());
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    expect('${result.stdout}', contains('Approved.'));

    final reopened = await DearthHub.start(_config(data));
    try {
      final row = (await reopened.db.select(reopened.db.pairings).get()).singleWhere((r) => r.id == pairingId);
      expect(row.role, DeviceRole.kidRoom, reason: 'approve without --role keeps the requested role');
      expect(row.admin, isTrue, reason: 'approve without --admin keeps the pending admin flag');
      expect(row.status, 'approved');
    } finally {
      await reopened.stop();
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('CLI: an invalid role is refused before opening or changing the database', () async {
    final data = p.join(dir.path, 'data');
    final result = await _cli(['enroll', '--name', 'Bad', '--role', 'bogus'], dataDir: data, port: await _freePort());
    expect(result.exitCode, 2, reason: '${result.stdout}\n${result.stderr}');
    expect('${result.stderr}', contains('Unknown or unassignable device role'));
    expect(File(p.join(data, 'dearth.db')).existsSync(), isFalse);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('CLI: enroll/approve/reset-admin refuse a running Hub and a listening Hub port', () async {
    final data = p.join(dir.path, 'data');
    final hub = await DearthHub.start(_config(data));
    try {
      for (final args in [
        ['enroll', '--name', 'Second', '--role', 'kitchen'],
        ['approve', 'ABC234'],
        ['reset-admin'],
      ]) {
        final result = await _cli(args, dataDir: data, port: hub.port);
        expect(result.exitCode, isNot(0), reason: '$args → ${result.stdout}\n${result.stderr}');
        expect('${result.stderr}', allOf(contains('Hub'), contains('stop')), reason: '$args');
      }

      // Another data directory acquires its own lock, then the listening check
      // catches the Hub bound to the configured port (like restore).
      final other = p.join(dir.path, 'other');
      final result = await _cli(['enroll', '--name', 'Other', '--role', 'kitchen'], dataDir: other, port: hub.port);
      expect(result.exitCode, isNot(0), reason: '${result.stdout}\n${result.stderr}');
      expect('${result.stderr}', allOf(contains('listening'), contains('stop')));
      expect(File(p.join(other, 'dearth.db')).existsSync(), isFalse, reason: 'refused before opening the database');
    } finally {
      await hub.stop();
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
