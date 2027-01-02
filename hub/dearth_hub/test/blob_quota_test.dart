import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_hub/src/api/context.dart';
import 'package:dearth_hub/src/api/core_routes.dart';
import 'package:dearth_hub/src/api/http_utils.dart';
import 'package:dearth_hub/src/rate_limit.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show Fetcher;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shelf/shelf.dart' show Pipeline;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import 'package:test/test.dart';

Future<DearthHub> _start(Directory dir, Fetcher fetcher) async {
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
    ),
    inMemory: true,
    fetcher: fetcher,
  );
  addTearDown(hub.stop);
  return hub;
}

Future<Map<String, Object?>> _pair(DearthHub hub) async {
  Uri u(String path) => Uri.parse('http://127.0.0.1:${hub.port}$path');
  final start = await http.post(u('/api/pair/start'), headers: {'content-type': 'application/json'}, body: jsonEncode({'name': 'Display', 'platform': 'test', 'role': 'kitchen'}));
  expect(start.statusCode, 200, reason: start.body);
  final body = jsonDecode(start.body) as Map<String, Object?>;
  final status = await http.post(u('/api/pair/status'), headers: {'content-type': 'application/json'}, body: jsonEncode({'pairingId': body['pairingId'], 'secret': body['secret']}));
  expect(status.statusCode, 200, reason: status.body);
  return jsonDecode(status.body) as Map<String, Object?>;
}

HubContext _contextWith(DearthHub hub, UploadQuota uploadQuota) => HubContext(
      config: hub.context.config,
      kernel: hub.context.kernel,
      auth: hub.context.auth,
      connections: hub.context.connections,
      blobs: hub.context.blobs,
      backups: hub.context.backups,
      integrations: hub.context.integrations,
      recipes: hub.context.recipes,
      scheduler: hub.context.scheduler,
      jobs: hub.context.jobs,
      google: hub.context.google,
      updates: hub.context.updates,
      fetcher: hub.context.fetcher,
      publicFetcher: hub.context.publicFetcher,
      vault: hub.context.vault,
      homeAssistant: hub.context.homeAssistant,
      uploadQuota: uploadQuota,
    );

Future<HttpServer> _serveCore(HubContext ctx) async {
  final router = Router();
  mountCoreRoutes(router, ctx);
  final handler = const Pipeline()
      .addMiddleware(callerKeyMiddleware(const []))
      .addMiddleware(securityHeaders())
      .addMiddleware(errorMiddleware())
      .addHandler(router.call);
  final server = await shelf_io.serve(handler, InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  return server;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('SEC-17: a low-quota /api/img caller joining a slow job-started fetch never overshoots its allowance', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-img-low-quota');
    addTearDown(() => dir.delete(recursive: true));
    final jpeg = [0xFF, 0xD8, 0xFF, 0xE0, ...List<int>.filled(996, 6)];
    final gate = Completer<void>();
    var downloads = 0;
    final fetcher = Fetcher(
      client: MockClient((req) async {
        downloads++;
        await gate.future;
        return http.Response.bytes(jpeg, 200, headers: {'content-type': 'image/jpeg'});
      }),
      maxRetries: 0,
    );
    final hub = await _start(dir, fetcher);
    final adult = await _pair(hub);
    final token = adult['token']! as String;
    final deviceId = adult['deviceId']! as String;
    const otherBytes = 400;
    final quota = UploadQuota(otherBytes: otherBytes, otherFiles: 20);
    final server = await _serveCore(_contextWith(hub, quota));
    final url = Uri.parse('https://img.example/job-slow');
    final job = hub.context.blobs.fetchRemoteImage(fetcher, url);
    for (var i = 0; i < 200 && downloads == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(downloads, 1);
    final uri = Uri.parse('http://127.0.0.1:${server.port}/api/img?u=${Uri.encodeQueryComponent(url.toString())}');
    final request = http.get(uri, headers: {'authorization': 'Bearer $token'});
    for (var i = 0; i < 200 && quota.remaining(deviceId, DeviceRole.kitchen).bytes == otherBytes; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(quota.remaining(deviceId, DeviceRole.kitchen), (bytes: 0, files: 19), reason: 'reserved all remaining bytes before awaiting');
    gate.complete();
    final res = await request;
    expect(res.statusCode, 429, reason: res.body);
    expect((jsonDecode(res.body) as Map<String, Object?>)['error'], 'image_quota');
    expect(await job, isNotNull);
    expect(downloads, 1);
    expect(quota.used(deviceId), (bytes: 0, files: 0), reason: 'the rejected join is not charged');
    expect(quota.remaining(deviceId, DeviceRole.kitchen), (bytes: otherBytes, files: 20), reason: 'the reservation is released');
  });

  test('SEC-17: a small remaining quota cannot download a larger image or bypass the cap', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-img-oversize-quota');
    addTearDown(() => dir.delete(recursive: true));
    final jpeg = [0xFF, 0xD8, 0xFF, 0xE0, ...List<int>.filled(996, 7)]; // 1000 bytes
    var downloads = 0;
    final fetcher = Fetcher(
      client: MockClient((req) async {
        downloads++;
        return http.Response.bytes(jpeg, 200, headers: {'content-type': 'image/jpeg'});
      }),
      maxRetries: 0,
    );
    final hub = await _start(dir, fetcher);
    final adult = await _pair(hub);
    final token = adult['token']! as String;
    final deviceId = adult['deviceId']! as String;
    final quota = UploadQuota(otherBytes: 10000, otherFiles: 20);
    quota.charge(deviceId, 9600); // 400 bytes and 19 files remain
    final server = await _serveCore(_contextWith(hub, quota));
    final uri = Uri.parse('http://127.0.0.1:${server.port}/api/img?u=${Uri.encodeQueryComponent('https://img.example/too-big')}');
    final res = await http.get(uri, headers: {'authorization': 'Bearer $token'});
    expect(res.statusCode, 429, reason: res.body);
    expect((jsonDecode(res.body) as Map<String, Object?>)['error'], 'image_quota');
    expect(quota.used(deviceId), (bytes: 9600, files: 1));
    expect(quota.remaining(deviceId, DeviceRole.kitchen), (bytes: 400, files: 19), reason: 'the refused fetch releases its reservation');
    expect(await hub.context.blobs.byOrigin('https://img.example/too-big'), isNull);
    expect(downloads, 1);
  });

  test('SEC-17: a joining /api/img caller with enough allowance is charged the downloaded bytes', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-img-fit-quota');
    addTearDown(() => dir.delete(recursive: true));
    final jpeg = [0xFF, 0xD8, 0xFF, 0xE0, ...List<int>.filled(996, 6)];
    final gate = Completer<void>();
    var downloads = 0;
    final fetcher = Fetcher(
      client: MockClient((req) async {
        downloads++;
        await gate.future;
        return http.Response.bytes(jpeg, 200, headers: {'content-type': 'image/jpeg'});
      }),
      maxRetries: 0,
    );
    final hub = await _start(dir, fetcher);
    final adult = await _pair(hub);
    final token = adult['token']! as String;
    final deviceId = adult['deviceId']! as String;
    const otherBytes = 10000;
    final quota = UploadQuota(otherBytes: otherBytes, otherFiles: 20);
    final server = await _serveCore(_contextWith(hub, quota));
    final url = Uri.parse('https://img.example/job-fits');
    final job = hub.context.blobs.fetchRemoteImage(fetcher, url);
    for (var i = 0; i < 200 && downloads == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final uri = Uri.parse('http://127.0.0.1:${server.port}/api/img?u=${Uri.encodeQueryComponent(url.toString())}');
    final request = http.get(uri, headers: {'authorization': 'Bearer $token'});
    for (var i = 0; i < 200 && quota.remaining(deviceId, DeviceRole.kitchen).bytes == otherBytes; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    gate.complete();
    final res = await request;
    expect(res.statusCode, 200, reason: res.body);
    expect(await job, isNotNull);
    expect(downloads, 1);
    expect(quota.used(deviceId), (bytes: jpeg.length, files: 1));
    expect(quota.remaining(deviceId, DeviceRole.kitchen), (bytes: otherBytes - jpeg.length, files: 19));
  });
}
