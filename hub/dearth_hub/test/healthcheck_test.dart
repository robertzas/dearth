import 'dart:io';

import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('dearth-healthcheck-test'));
  tearDown(() => dir.delete(recursive: true));

  test('HUB-07: healthcheck URL follows the bind host and brackets IPv6', () {
    for (final wildcard in ['', '   ', '0.0.0.0', '::', '[::]']) {
      expect(healthcheckHost(wildcard), '127.0.0.1', reason: '"$wildcard"');
      expect(healthcheckUrl(host: wildcard, port: 8080).toString(), 'http://127.0.0.1:8080/api/health', reason: '"$wildcard"');
    }
    expect(healthcheckUrl(host: '127.0.0.1', port: 8080).toString(), 'http://127.0.0.1:8080/api/health');
    expect(healthcheckUrl(host: '127.0.0.2', port: 9123).toString(), 'http://127.0.0.2:9123/api/health');
    expect(healthcheckUrl(host: '10.0.1.20', port: 8080).toString(), 'http://10.0.1.20:8080/api/health');
    expect(healthcheckUrl(host: '::1', port: 8080).toString(), 'http://[::1]:8080/api/health');
    expect(healthcheckUrl(host: 'fd00::1', port: 8080).toString(), 'http://[fd00::1]:8080/api/health');
    expect(healthcheckUrl(host: 'localhost', port: 8080).toString(), 'http://localhost:8080/api/health');
  });

  test('HUB-07: healthcheck config parsing reads host/port without creating data files', () {
    final data = p.join(dir.path, 'never-created');
    final target = HubConfig.healthcheckTarget({'DEARTH_DATA_DIR': data, 'DEARTH_HOST': '127.0.0.2', 'DEARTH_PORT': '9090'});
    expect(target, (host: '127.0.0.2', port: 9090));
    expect(Directory(data).existsSync(), isFalse, reason: 'the data dir is not prepared');
    expect(File(p.join(data, 'secret.key')).existsSync(), isFalse, reason: 'no secret key is generated');
    expect(HubConfig.healthcheckTarget(const {}), (host: '0.0.0.0', port: 8080));
    expect(HubConfig.healthcheckTarget(const {'DEARTH_HOST': ' ::1 ', 'DEARTH_PORT': ''}), (host: '::1', port: 8080));
    expect(() => HubConfig.healthcheckTarget(const {'DEARTH_PORT': '0'}), throwsFormatException);
  });

  test('HUB-07: a Hub bound to a specific loopback address answers at the healthcheck URL', () async {
    final hub = await DearthHub.start(
      HubConfig(
        dataDir: dir.path,
        secretKey: 'a' * 64,
        port: 0,
        host: '127.0.0.2',
        fakeProviders: true,
        adminPassword: 'test-admin',
        jobsEnabled: false,
      ),
      inMemory: true,
    );
    addTearDown(hub.stop);
    final url = healthcheckUrl(host: '127.0.0.2', port: hub.port);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final res = await (await client.getUrl(url)).close();
    await res.drain<void>();
    expect(res.statusCode, 200, reason: '$url');
  });
}
