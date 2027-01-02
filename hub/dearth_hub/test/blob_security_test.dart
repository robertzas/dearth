import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_hub/src/api/admin_routes.dart';
import 'package:dearth_hub/src/api/context.dart';
import 'package:dearth_hub/src/api/core_routes.dart';
import 'package:dearth_hub/src/api/http_utils.dart';
import 'package:dearth_hub/src/rate_limit.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show Fetcher;
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import 'package:test/test.dart';

const _admin = {'x-dearth-admin': 'test-admin'};

Future<DearthHub> _start(Directory dir, {Fetcher? fetcher, bool useVips = true}) async {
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
      useVips: useVips,
    ),
    inMemory: true,
    fetcher: fetcher,
  );
  addTearDown(hub.stop);
  return hub;
}

Uri _u(DearthHub hub, String path) => Uri.parse('http://127.0.0.1:${hub.port}$path');

Future<Map<String, Object?>> _pair(DearthHub hub, {String role = 'kitchen', String name = 'Display'}) async {
  final start = await http.post(_u(hub, '/api/pair/start'), headers: {'content-type': 'application/json'}, body: jsonEncode({'name': name, 'platform': 'test', 'role': role}));
  expect(start.statusCode, 200, reason: start.body);
  final body = jsonDecode(start.body) as Map<String, Object?>;
  final status = await http.post(_u(hub, '/api/pair/status'), headers: {'content-type': 'application/json'}, body: jsonEncode({'pairingId': body['pairingId'], 'secret': body['secret']}));
  expect(status.statusCode, 200, reason: status.body);
  return jsonDecode(status.body) as Map<String, Object?>;
}

HubContext _contextWith(DearthHub hub, {UploadQuota? uploadQuota, BlobStore? blobs}) => HubContext(
      config: hub.context.config,
      kernel: hub.context.kernel,
      auth: hub.context.auth,
      connections: hub.context.connections,
      blobs: blobs ?? hub.context.blobs,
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
      uploadQuota: uploadQuota ?? hub.context.uploadQuota,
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

Future<ProcessResult> _fakeVips(String executable, List<String> args) async {
  if (args.first == '--version') return ProcessResult(0, 0, 'vips', '');
  final out = args[2].split('[').first;
  await File(out).writeAsBytes([0xFF, 0xD8, 0xFF, 0xD9]);
  return ProcessResult(0, 0, '', '');
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  test('SEC-5: MIME allowlist keeps images/audio inline and normalizes everything else at storage', () async {
    expect(BlobStore.safeMime('image/jpeg'), 'image/jpeg');
    expect(BlobStore.safeMime('IMAGE/PNG; charset=x'), 'image/png');
    expect(BlobStore.safeMime('audio/mpeg'), 'audio/mpeg');
    expect(BlobStore.safeMime('audio/mp4'), 'audio/mp4');
    for (final bad in ['text/html', 'image/svg+xml', 'application/javascript', 'text/javascript', 'application/pdf', '']) {
      expect(BlobStore.safeMime(bad), 'application/octet-stream', reason: bad);
    }

    final dir = await Directory.systemTemp.createTemp('dearth-blob-mime');
    addTearDown(() => dir.delete(recursive: true));
    final db = openHubDatabase(inMemory: true);
    addTearDown(db.close);
    final blobs = BlobStore(db, p.join(dir.path, 'blobs'), useVips: false);

    final html = await blobs.put(utf8.encode('<script>alert(1)</script>'), mime: 'text/html');
    expect(html.mime, 'application/octet-stream');
    final svg = await blobs.put(utf8.encode('<svg onload=alert(1)>'), mime: 'image/svg+xml');
    expect(svg.mime, 'application/octet-stream');
    final audio = await blobs.put([0x49, 0x44, 0x33, 1, 2, 3], mime: 'audio/mpeg');
    expect(audio.mime, 'audio/mpeg');

    final jpeg = [0xFF, 0xD8, 0xFF, 0xE0, ...utf8.encode('picture')];
    final upload = await blobs.putUpload(Stream.value(jpeg), requestedMime: 'image/jpeg');
    expect(upload.mime, 'image/jpeg');
    final uploadHtml = await blobs.putUpload(Stream.value(utf8.encode('<html>')), requestedMime: 'text/html', allowNonImage: true);
    expect(uploadHtml.mime, 'application/octet-stream');
    final uploadSvg = await blobs.putUpload(Stream.value(utf8.encode('<svg>')), requestedMime: 'image/svg+xml', allowNonImage: true);
    expect(uploadSvg.mime, 'application/octet-stream');
    await expectLater(blobs.putUpload(Stream.value(utf8.encode('<html>')), requestedMime: 'text/html'), throwsFormatException);
    // Temp files are cleaned up on success and failure.
    final tmp = Directory(p.join(dir.path, 'blobs', '.tmp'));
    final left = tmp.existsSync() ? tmp.listSync() : const <FileSystemEntity>[];
    expect(left, isEmpty);
  });

  test('SEC-5: legacy HTML/SVG rows are served as sandboxed downloads; images/audio stay inline', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-blob-serve');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir);
    Future<String> legacy(String mime, List<int> bytes) async {
      final sha = crypto.sha256.convert(bytes).toString();
      final file = hub.context.blobs.fileFor(sha);
      file.parent.createSync(recursive: true);
      await file.writeAsBytes(bytes);
      await hub.db.into(hub.db.blobs).insert(BlobsCompanion.insert(sha: sha, mime: mime, bytes: bytes.length, createdMs: 0));
      return sha;
    }

    final htmlBody = utf8.encode('<!doctype html><script>alert(1)</script>');
    for (final (mime, bytes) in [('text/html', htmlBody), ('image/svg+xml', utf8.encode('<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)"/>'))]) {
      final sha = await legacy(mime, bytes);
      final res = await http.get(_u(hub, '/api/blobs/$sha'), headers: _admin);
      expect(res.statusCode, 200, reason: mime);
      expect(res.headers['content-type'], 'application/octet-stream', reason: mime);
      expect(res.headers['content-disposition'], startsWith('attachment'), reason: mime);
      expect(res.headers['content-security-policy'], "default-src 'none'; sandbox", reason: mime);
      expect(res.headers['x-content-type-options'], 'nosniff');
      expect(res.bodyBytes, bytes);
    }

    // Safe inline legacy image and audio remain renderable.
    final imageBytes = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3];
    final imageSha = await legacy('image/jpeg', imageBytes);
    final image = await http.get(_u(hub, '/api/blobs/$imageSha'), headers: _admin);
    expect(image.statusCode, 200);
    expect(image.headers['content-type'], 'image/jpeg');
    expect(image.headers['content-disposition'], isNull);
    expect(image.headers['content-security-policy'], isNot("default-src 'none'; sandbox"));
    expect(image.bodyBytes, imageBytes);

    final audioBytes = [0x49, 0x44, 0x33, 9, 8, 7];
    final audioSha = await legacy('audio/mpeg', audioBytes);
    final audio = await http.get(_u(hub, '/api/blobs/$audioSha'), headers: _admin);
    expect(audio.statusCode, 200);
    expect(audio.headers['content-type'], 'audio/mpeg');
    expect(audio.headers['content-disposition'], isNull);
    expect(audio.bodyBytes, audioBytes);
  });

  test('SEC-5: admin blob PUT streams and normalizes MIME, verifying the sha before storing', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-admin-blob');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir);
    final html = utf8.encode('<html><script>alert(1)</script></html>');
    final sha = crypto.sha256.convert(html).toString();
    final put = await http.put(_u(hub, '/api/admin/blobs/$sha'), headers: {..._admin, 'content-type': 'text/html'}, body: html);
    expect(put.statusCode, 200, reason: put.body);
    final row = await hub.context.blobs.entry(sha);
    expect(row?.mime, 'application/octet-stream');
    final get = await http.get(_u(hub, '/api/blobs/$sha'), headers: _admin);
    expect(get.headers['content-type'], 'application/octet-stream');
    expect(get.headers['content-disposition'], startsWith('attachment'));

    // A mismatched sha is rejected before the bytes are stored.
    final wrongSha = '0' * 64;
    final wrong = await http.put(_u(hub, '/api/admin/blobs/$wrongSha'), headers: {..._admin, 'content-type': 'image/jpeg'}, body: [0xFF, 0xD8, 0xFF, 1, 2]);
    expect(wrong.statusCode, 400);
    expect((jsonDecode(wrong.body) as Map)['error'], 'sha_mismatch');
    expect(await hub.context.blobs.entry(wrongSha), isNull);
    expect(await hub.context.blobs.entry(crypto.sha256.convert([0xFF, 0xD8, 0xFF, 1, 2]).toString()), isNull);

    // Declared oversize is refused before the body is read or buffered.
    final adminRouter = Router();
    mountAdminRoutes(adminRouter, _contextWith(hub));
    final adminHandler = const Pipeline().addMiddleware(errorMiddleware()).addHandler(adminRouter.call);
    final oversize = await adminHandler(
      Request(
        'PUT',
        Uri.parse('http://localhost/api/admin/blobs/$wrongSha'),
        headers: {..._admin, 'content-type': 'image/jpeg', 'content-length': '${BlobStore.maxUploadBytes + 1}'},
        body: const Stream<List<int>>.empty(),
      ),
    );
    expect(oversize.statusCode, 413);
  });

  test('HUB-22: export with blobs and missing-blob checks handle more than 1000 SHAs', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-export-blobs');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir);
    final shas = <String>[];
    await hub.db.batch((batch) {
      for (var i = 0; i < 1200; i++) {
        final sha = crypto.sha256.convert(utf8.encode('blob-$i')).toString();
        shas.add(sha);
        batch.insert(hub.db.blobs, BlobsCompanion.insert(sha: sha, mime: 'image/jpeg', bytes: 1, createdMs: 0));
        batch.insert(hub.db.notes, NotesCompanion.insert(id: 'n-$i', blobRef: Value(sha)));
      }
    });

    final export = await http.get(_u(hub, '/api/admin/export?blobs=1'), headers: _admin);
    expect(export.statusCode, 200, reason: export.body);
    final exported = ((jsonDecode(export.body) as Map)['blobs'] as List).cast<Map<String, Object?>>();
    expect(exported, hasLength(1200));
    expect(exported.map((b) => b['sha']).toSet(), shas.toSet());

    final missing = await http.post(_u(hub, '/api/admin/blobs/missing'), headers: _admin, body: jsonEncode({'shas': shas}));
    expect(missing.statusCode, 200, reason: missing.body);
    expect(((jsonDecode(missing.body) as Map)['missing'] as List), hasLength(1200));
  });

  test('SEC-5/17: upload quota reserves atomically, refunds failures, and charges raw bytes', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-upload-quota');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir);
    final pair = await _pair(hub);
    final token = pair['token']! as String;
    final deviceId = pair['deviceId']! as String;

    // Unit: reservations block concurrent over-quota candidates and refund.
    var now = DateTime.utc(2026, 12, 2);
    final unit = UploadQuota(otherBytes: 100, otherFiles: 5, maxInFlightPerDevice: 1, maxInFlightGlobal: 4, clock: () => now);
    final r1 = unit.reserve(deviceId, DeviceRole.kitchen, bytes: 60);
    expect(() => unit.reserve(deviceId, DeviceRole.kitchen, bytes: 10), throwsStateError, reason: 'per-device in-flight cap');
    r1.commit(60);
    expect(unit.used(deviceId).bytes, 60);
    expect(unit.remaining(deviceId, DeviceRole.kitchen).bytes, 40);
    expect(() => unit.reserve(deviceId, DeviceRole.kitchen, bytes: 50), throwsStateError);
    final r2 = unit.reserve(deviceId, DeviceRole.kitchen, bytes: 30);
    r2.release();
    expect(unit.used(deviceId).bytes, 60, reason: 'released reservation is not charged');
    final r3 = unit.reserve(deviceId, DeviceRole.kitchen, bytes: 30);
    r3.commit(12);
    expect(unit.used(deviceId).bytes, 72, reason: 'commit settles to actual bytes');
    now = now.add(const Duration(days: 1));
    expect(unit.used(deviceId).bytes, 0);

    // Route: a normalized image is charged its raw uploaded bytes, not the
    // tiny processed output.
    final quota = UploadQuota(otherBytes: 10000, otherFiles: 10);
    final fakeBlobs = BlobStore(hub.db, hub.context.blobs.dir, run: _fakeVips);
    final server = await _serveCore(_contextWith(hub, uploadQuota: quota, blobs: fakeBlobs));
    Uri s(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');
    final raw = [0xFF, 0xD8, 0xFF, 0xE0, ...List<int>.filled(2000, 7)];
    final up = await http.post(s('/api/blobs?normalize=1'), headers: {'authorization': 'Bearer $token', 'content-type': 'image/jpeg'}, body: raw);
    expect(up.statusCode, 200, reason: up.body);
    final upJson = jsonDecode(up.body) as Map<String, Object?>;
    expect(upJson['bytes'], lessThan(raw.length), reason: 'normalized output is smaller');
    expect(quota.used(deviceId).bytes, raw.length, reason: 'charged raw upload bytes');
    expect(quota.used(deviceId).files, 1);

    // Failed upload refunds its reservation and leaves no temp files.
    final badQuota = UploadQuota(otherBytes: 2000, otherFiles: 10);
    final server2 = await _serveCore(_contextWith(hub, uploadQuota: badQuota));
    final bad = await http.post(Uri.parse('http://127.0.0.1:${server2.port}/api/blobs'), headers: {'authorization': 'Bearer $token', 'content-type': 'image/jpeg'}, body: utf8.encode('not an image'));
    expect(bad.statusCode, 415, reason: bad.body);
    expect(badQuota.used(deviceId).bytes, 0);
    final tmp = Directory(p.join(hub.context.blobs.dir, '.tmp'));
    final left = tmp.existsSync() ? tmp.listSync().whereType<File>().where((f) => p.basename(f.path).startsWith('upload-')) : const <File>[];
    expect(left, isEmpty);
  });

  test('SEC-5: concurrent uploads cannot both pass the quota check; total holds stay under the limit', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-upload-race');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir);
    final pair = await _pair(hub);
    final token = pair['token']! as String;
    final deviceId = pair['deviceId']! as String;
    final quota = UploadQuota(otherBytes: 100, otherFiles: 10);
    final server = await _serveCore(_contextWith(hub, uploadQuota: quota));
    final uri = Uri.parse('http://127.0.0.1:${server.port}/api/blobs');
    final client = http.Client();
    addTearDown(client.close);

    final jpeg = [0xFF, 0xD8, 0xFF, 0xE0, ...List<int>.filled(56, 1)]; // 60 bytes
    final first = http.StreamedRequest('POST', uri);
    first.headers.addAll({'authorization': 'Bearer $token', 'content-type': 'image/jpeg'});
    first.contentLength = jpeg.length;
    final firstResponse = client.send(first);
    first.sink.add(jpeg.sublist(0, 10));
    // Wait until the server has atomically reserved the declared 60 bytes, so
    // the concurrent request sees the reduced quota regardless of CI speed.
    for (var i = 0; i < 500 && quota.remaining(deviceId, DeviceRole.kitchen).bytes == 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(quota.remaining(deviceId, DeviceRole.kitchen).bytes, 40, reason: 'the first upload holds its reservation before the second arrives');
    final second = await http.post(uri, headers: {'authorization': 'Bearer $token', 'content-type': 'image/jpeg'}, body: jpeg);
    expect(second.statusCode, 413, reason: 'remaining 40 bytes cannot fit a 60-byte upload: ${second.body}');
    first.sink.add(jpeg.sublist(10));
    await first.sink.close();
    final firstRes = await http.Response.fromStream(await firstResponse);
    expect(firstRes.statusCode, 200, reason: firstRes.body);
    expect(quota.used(deviceId).bytes, jpeg.length);
    expect(quota.used(deviceId).files, 1);
  });

  test('SEC-5/17: /api/img is role-gated and charged to the device quota, cached hits stay free', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-img-quota');
    addTearDown(() => dir.delete(recursive: true));
    final jpeg = [0xFF, 0xD8, 0xFF, 0xE0, ...List<int>.filled(996, 3)]; // 1000 bytes
    var downloads = 0;
    final fetcher = Fetcher(
      client: MockClient((req) async {
        downloads++;
        return http.Response.bytes(jpeg, 200, headers: {'content-type': 'image/jpeg'});
      }),
      maxRetries: 0,
    );
    final hub = await _start(dir, fetcher: fetcher);
    final adult = await _pair(hub);
    final adultToken = adult['token']! as String;
    final adultId = adult['deviceId']! as String;
    final kid = await _pair(hub, role: DeviceRole.kidRoom);
    final kidToken = kid['token']! as String;
    final quota = UploadQuota(otherBytes: 1000, otherFiles: 10);
    final server = await _serveCore(_contextWith(hub, uploadQuota: quota));
    Uri img(String url) => Uri.parse('http://127.0.0.1:${server.port}/api/img?u=${Uri.encodeQueryComponent(url)}');

    expect((await http.get(img('https://img.example/a'), headers: {'authorization': 'Bearer $kidToken'})).statusCode, 403);
    final first = await http.get(img('https://img.example/a'), headers: {'authorization': 'Bearer $adultToken'});
    expect(first.statusCode, 200, reason: first.body);
    expect(downloads, 1);
    expect(quota.used(adultId).bytes, jpeg.length);
    expect(quota.used(adultId).files, 1);

    // The quota is exhausted for new URLs, but the cached address is still served.
    final second = await http.get(img('https://img.example/b'), headers: {'authorization': 'Bearer $adultToken'});
    expect(second.statusCode, 429, reason: second.body);
    expect((jsonDecode(second.body) as Map)['error'], 'image_quota');
    final cached = await http.get(img('https://img.example/a'), headers: {'authorization': 'Bearer $adultToken'});
    expect(cached.statusCode, 200);
    expect(downloads, 1, reason: 'third request was a cache hit');
  });

  test('SEC-5/17: remote image cache keys include headers, separate from public /api/img', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-img-headers');
    addTearDown(() => dir.delete(recursive: true));
    final db = openHubDatabase(inMemory: true);
    addTearDown(db.close);
    final blobs = BlobStore(db, p.join(dir.path, 'blobs'), useVips: false);
    final asked = <Map<String, String>>[];
    final fetcher = Fetcher(
      maxRetries: 0,
      client: MockClient((req) async {
        asked.add({...req.headers});
        final auth = req.headers['authorization'] ?? 'public';
        return http.Response.bytes([0xFF, 0xD8, 0xFF, 0xE0, ...utf8.encode(auth)], 200, headers: {'content-type': 'image/jpeg'});
      }),
    );
    final url = Uri.parse('https://photos.example/pick/1');
    final a = await blobs.fetchRemoteImage(fetcher, url, headers: const {'Authorization': 'Bearer secret-a'});
    final b = await blobs.fetchRemoteImage(fetcher, url, headers: const {'Authorization': 'Bearer secret-b'});
    final pub = await blobs.fetchRemoteImage(fetcher, url);
    expect(asked, hasLength(3));
    expect({a!.sha, b!.sha, pub!.sha}, hasLength(3));
    // Header names are case-insensitive; the same credentials hit the same row.
    final again = await blobs.fetchRemoteImage(fetcher, url, headers: const {'authorization': 'Bearer secret-a'});
    expect(again!.sha, a.sha);
    expect(asked, hasLength(3));
    final origins = [for (final o in await db.select(db.blobOrigins).get()) o.origin];
    expect(origins, contains(url.toString()));
    expect(origins, everyElement(isNot(contains('secret-a'))));
    expect(origins, everyElement(isNot(contains('secret-b'))));
  });

  test('SEC-5/17: /api/img never reuses or joins a header-authenticated photo fetch', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-img-header-public');
    addTearDown(() => dir.delete(recursive: true));
    final asked = <String>[];
    final fetcher = Fetcher(
      maxRetries: 0,
      client: MockClient((req) async {
        final auth = req.headers['authorization'];
        asked.add(auth ?? 'public');
        return http.Response.bytes([0xFF, 0xD8, 0xFF, 0xE0, ...utf8.encode(auth ?? 'public')], 200, headers: {'content-type': 'image/jpeg'});
      }),
    );
    final hub = await _start(dir, fetcher: fetcher);
    final adult = await _pair(hub);
    final token = adult['token']! as String;
    final url = Uri.parse('https://photos.example/private.jpg');
    final authenticated = await hub.context.blobs.fetchRemoteImage(fetcher, url, headers: const {'Authorization': 'Bearer secret-photo'});
    expect(asked, ['Bearer secret-photo']);
    final quota = UploadQuota(otherBytes: 10000, otherFiles: 10);
    final server = await _serveCore(_contextWith(hub, uploadQuota: quota));
    final res = await http.get(Uri.parse('http://127.0.0.1:${server.port}/api/img?u=${Uri.encodeQueryComponent(url.toString())}'), headers: {'authorization': 'Bearer $token'});
    expect(res.statusCode, 200, reason: res.body);
    expect(asked, ['Bearer secret-photo', 'public'], reason: '/api/img must fetch without any authenticated credentials');
    final pub = await hub.context.blobs.byOrigin(url.toString());
    expect(pub, isNotNull);
    expect(pub!.sha, isNot(authenticated!.sha));
    expect(res.headers['x-blob-sha'], pub.sha);
  });

  test('SEC-5: /api/img keeps the original MIME (PNG/WebP/GIF) when no JPEG variant is made', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-img-mime');
    addTearDown(() => dir.delete(recursive: true));
    final png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4, 5, 6, 7, 8, 9];
    final webp = [0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50, ...List<int>.filled(8, 0)];
    final gif = [0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 1, 2, 3, 4, 5, 6, 7, 8];
    final media = <String, (List<int>, String)>{
      'https://img.example/pic.png': (png, 'image/png'),
      'https://img.example/pic.webp': (webp, 'image/webp'),
      'https://img.example/pic.gif': (gif, 'image/gif'),
    };
    final fetcher = Fetcher(
      client: MockClient((req) async {
        final (bytes, mime) = media[req.url.toString()]!;
        return http.Response.bytes(bytes, 200, headers: {'content-type': mime});
      }),
      maxRetries: 0,
    );
    final hub = await _start(dir, fetcher: fetcher, useVips: false);
    final adult = await _pair(hub);
    final token = adult['token']! as String;
    final server = await _serveCore(_contextWith(hub));
    for (final MapEntry(key: url, value: (bytes, mime)) in media.entries) {
      final res = await http.get(
        Uri.parse('http://127.0.0.1:${server.port}/api/img?u=${Uri.encodeQueryComponent(url)}'),
        headers: {'authorization': 'Bearer $token'},
      );
      expect(res.statusCode, 200, reason: url);
      expect(res.headers['content-type'], mime, reason: url);
      expect(res.bodyBytes, bytes, reason: url);
    }
  });

  test('SEC-5: putImage temporary files live under the blob directory and are removed', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-putimage');
    addTearDown(() => dir.delete(recursive: true));
    final db = openHubDatabase(inMemory: true);
    addTearDown(db.close);
    String? seenInput;
    final blobs = BlobStore(db, p.join(dir.path, 'blobs'), run: (tool, args) async {
      if (args.first == '--version') return ProcessResult(0, 0, 'vips', '');
      if (tool != 'vips' || args.first != 'thumbnail') return ProcessResult(0, 0, '', '');
      seenInput = File(args[1]).path;
      final out = args[2].split('[').first;
      await File(out).writeAsBytes([0xFF, 0xD8, 0xFF, 0xD9]);
      return ProcessResult(0, 0, '', '');
    });
    final entry = await blobs.putImage([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
    expect(entry.mime, 'image/jpeg');
    expect(seenInput, startsWith(p.join(dir.path, 'blobs', '.tmp')));
    final tmp = Directory(p.join(dir.path, 'blobs', '.tmp'));
    final left = tmp.existsSync() ? tmp.listSync() : const <FileSystemEntity>[];
    expect(left, isEmpty);
  });

  test('SEC-5/17: concurrent /api/img requests for one URL share a fetch and charge one reservation', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-img-race');
    addTearDown(() => dir.delete(recursive: true));
    final jpeg = [0xFF, 0xD8, 0xFF, 0xE0, ...List<int>.filled(996, 5)];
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
    final hub = await _start(dir, fetcher: fetcher);
    final adult = await _pair(hub);
    final token = adult['token']! as String;
    final deviceId = adult['deviceId']! as String;
    final quota = UploadQuota(otherFiles: 20);
    final server = await _serveCore(_contextWith(hub, uploadQuota: quota));
    final uri = Uri.parse('http://127.0.0.1:${server.port}/api/img?u=${Uri.encodeQueryComponent('https://img.example/shared')}');
    final both = [
      http.get(uri, headers: {'authorization': 'Bearer $token'}),
      http.get(uri, headers: {'authorization': 'Bearer $token'}),
    ];
    for (var i = 0; i < 200 && downloads == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(downloads, 1);
    // Both requests reach the shared in-flight fetch while it is held.
    await Future<void>.delayed(const Duration(milliseconds: 150));
    gate.complete();
    final responses = await Future.wait(both);
    expect(responses.map((r) => r.statusCode), [200, 200]);
    expect(downloads, 1, reason: 'one shared download');
    expect(quota.used(deviceId), (bytes: jpeg.length, files: 1));
  });

  test('SEC-5/17: /api/img joining a job-started fetch still reserves and charges quota', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-img-job-race');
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
    final hub = await _start(dir, fetcher: fetcher);
    final adult = await _pair(hub);
    final token = adult['token']! as String;
    final deviceId = adult['deviceId']! as String;
    const otherBytes = 10000;
    final quota = UploadQuota(otherBytes: otherBytes, otherFiles: 20);
    final server = await _serveCore(_contextWith(hub, uploadQuota: quota));
    final url = Uri.parse('https://img.example/job');
    // A job (or another display without a device quota) starts the download.
    final job = hub.context.blobs.fetchRemoteImage(fetcher, url);
    for (var i = 0; i < 200 && downloads == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(downloads, 1);
    final uri = Uri.parse('http://127.0.0.1:${server.port}/api/img?u=${Uri.encodeQueryComponent(url.toString())}');
    final request = http.get(uri, headers: {'authorization': 'Bearer $token'});
    // The route reserves before awaiting the shared fetch.
    for (var i = 0; i < 200 && quota.remaining(deviceId, DeviceRole.kitchen).bytes == otherBytes; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(quota.remaining(deviceId, DeviceRole.kitchen).bytes, lessThan(otherBytes), reason: 'reserved before awaiting');
    gate.complete();
    final res = await request;
    expect(res.statusCode, 200, reason: res.body);
    expect(await job, isNotNull);
    expect(downloads, 1);
    expect(quota.used(deviceId), (bytes: jpeg.length, files: 1));
  });

  test('SEC-5/17: a cached row whose file vanished is fetched with a fresh reservation; cached hits stay free', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-img-vanished');
    addTearDown(() => dir.delete(recursive: true));
    final db = openHubDatabase(inMemory: true);
    addTearDown(db.close);
    final blobs = BlobStore(db, p.join(dir.path, 'blobs'), useVips: false);
    final url = Uri.parse('https://img.example/gone');
    final stale = await blobs.put([0xFF, 0xD8, 0xFF, 0xE0, 1], mime: 'image/jpeg', origin: url.toString());
    blobs.fileFor(stale.sha).deleteSync();
    final jpeg = [0xFF, 0xD8, 0xFF, 0xE0, ...List<int>.filled(96, 2)];
    var downloads = 0;
    final fetcher = Fetcher(
      client: MockClient((req) async {
        downloads++;
        return http.Response.bytes(jpeg, 200, headers: {'content-type': 'image/jpeg'});
      }),
      maxRetries: 0,
    );
    final quota = UploadQuota(otherBytes: 1000, otherFiles: 5);
    final entry = await blobs.fetchRemoteImage(fetcher, url, quota: quota, deviceId: 'dev', deviceRole: DeviceRole.kitchen);
    expect(entry, isNotNull);
    expect(downloads, 1);
    expect(quota.used('dev'), (bytes: jpeg.length, files: 1));
    expect(quota.remaining('dev', DeviceRole.kitchen), (bytes: 1000 - jpeg.length, files: 4));
    final cached = await blobs.fetchRemoteImage(fetcher, url, quota: quota, deviceId: 'dev', deviceRole: DeviceRole.kitchen);
    expect(cached!.sha, entry!.sha);
    expect(downloads, 1, reason: 'cached hit stays free even with no quota left');
    expect(quota.used('dev'), (bytes: jpeg.length, files: 1));
  });

  test('SEC-6/17: expired or oversized upload holds release cleanly', () async {
    final unit = UploadQuota(otherBytes: 10, otherFiles: 1);
    final r = unit.reserve('dev', DeviceRole.kitchen, bytes: 10);
    expect(unit.remaining('dev', DeviceRole.kitchen), (bytes: 0, files: 0));
    r.release();
    expect(unit.remaining('dev', DeviceRole.kitchen), (bytes: 10, files: 1));
    final r2 = unit.reserve('dev', DeviceRole.kitchen, bytes: 10);
    r2.commit(3);
    expect(unit.remaining('dev', DeviceRole.kitchen), (bytes: 7, files: 0));
    expect(unit.used('dev'), (bytes: 3, files: 1));
  });
}
