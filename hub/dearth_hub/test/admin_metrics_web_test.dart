import 'dart:convert';
import 'dart:io';

import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// OPS-12: /api/admin/metrics reports the same API-only web health as /api/health.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const admin = {'x-dearth-admin': 'test-admin'};

  Future<DearthHub> start(Directory dir, {String? webDir}) async {
    final hub = await DearthHub.start(
      HubConfig(
        dataDir: dir.path,
        secretKey: 'a' * 64,
        port: 0,
        host: '127.0.0.1',
        fakeProviders: true,
        adminPassword: 'test-admin',
        autoApprove: true,
        jobsEnabled: false,
        webDir: webDir,
        useVips: false,
      ),
      inMemory: true,
    );
    addTearDown(hub.stop);
    return hub;
  }

  Uri u(DearthHub hub, String path) => Uri.parse('http://127.0.0.1:${hub.port}$path');

  test('OPS-12: metrics web flag matches API-only health for missing and empty web dirs', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-metrics-web');
    addTearDown(() => dir.delete(recursive: true));
    final missing = p.join(dir.path, 'missing-web');
    final apiHub = await start(dir, webDir: missing);
    final health = await http.get(u(apiHub, '/api/health'));
    expect(health.statusCode, 200, reason: health.body);
    final healthBody = jsonDecode(health.body) as Map<String, Object?>;
    expect((healthBody['checks']! as Map)['web'], isTrue);
    final apiMetrics = await http.get(u(apiHub, '/api/admin/metrics'), headers: admin);
    expect(apiMetrics.statusCode, 200, reason: apiMetrics.body);
    expect((jsonDecode(apiMetrics.body) as Map<String, Object?>)['web'], isTrue);

    final brokenDir = await Directory.systemTemp.createTemp('dearth-metrics-web-broken');
    addTearDown(() => brokenDir.delete(recursive: true));
    final emptyWeb = Directory(p.join(brokenDir.path, 'empty-web'))..createSync();
    final brokenHub = await start(brokenDir, webDir: emptyWeb.path);
    final brokenHealth = await http.get(u(brokenHub, '/api/health'));
    expect(brokenHealth.statusCode, 503);
    final brokenHealthBody = jsonDecode(brokenHealth.body) as Map<String, Object?>;
    expect((brokenHealthBody['checks']! as Map)['web'], isFalse);
    final brokenMetrics = await http.get(u(brokenHub, '/api/admin/metrics'), headers: admin);
    expect(brokenMetrics.statusCode, 200, reason: brokenMetrics.body);
    expect((jsonDecode(brokenMetrics.body) as Map<String, Object?>)['web'], isFalse);
  });
}
