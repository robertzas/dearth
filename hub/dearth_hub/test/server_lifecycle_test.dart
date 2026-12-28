import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_hub/src/jobs/scheduler.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

Future<void> _until(FutureOr<bool> Function() done) async {
  final watch = Stopwatch()..start();
  while (!await done()) {
    if (watch.elapsed > const Duration(seconds: 10)) fail('it never happened');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class _TrackingClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async => throw UnimplementedError();

  @override
  void close() {
    closed = true;
    super.close();
  }
}

class _BlockingClient extends http.BaseClient {
  final entered = Completer<void>();
  final release = Completer<void>();
  bool closed = false;
  static final bytes = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (!entered.isCompleted) entered.complete();
    await release.future;
    return http.StreamedResponse(
      Stream.value(bytes),
      200,
      contentLength: bytes.length,
      headers: {'content-type': 'image/jpeg'},
    );
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

class _HeldJob implements HubJob {
  final _started = Completer<void>();
  final _release = Completer<void>();

  Future<void> get started => _started.future;
  void release() => _release.complete();

  @override
  String get id => 'held';

  @override
  Duration nextDelay() => const Duration(hours: 1);

  @override
  Future<void> run() async {
    if (!_started.isCompleted) _started.complete();
    await _release.future;
  }
}

class _StoppableHeldJob implements HubJob, StoppableJob {
  final _started = Completer<void>();
  final _stopRequested = Completer<void>();
  bool stopped = false;

  Future<void> get started => _started.future;

  @override
  String get id => 'stoppable-held';

  @override
  Duration nextDelay() => const Duration(hours: 1);

  @override
  void requestStop() {
    stopped = true;
    if (!_stopRequested.isCompleted) _stopRequested.complete();
  }

  @override
  Future<void> run() async {
    if (!_started.isCompleted) _started.complete();
    await _stopRequested.future;
  }
}

HubConfig _config(String dir) => HubConfig(
      dataDir: dir,
      secretKey: 'a' * 64,
      port: 0,
      host: '127.0.0.1',
      fakeProviders: true,
      adminPassword: 'test-admin',
      jobsEnabled: false,
      useVips: false,
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('dearth-server-lifecycle-test'));
  tearDown(() => dir.delete(recursive: true));

  test('HUB-2: stop waits for a held job to settle before closing the database or releasing the lock', () async {
    final data = p.join(dir.path, 'data');
    final cfg = _config(data);
    final hub = await DearthHub.start(cfg, listen: false);
    final held = _HeldJob();
    hub.context.scheduler.register(held);
    hub.context.scheduler.runNow('held', delay: Duration.zero);
    await held.started;

    var stopped = false;
    final stopping = hub.stop(idleLimit: const Duration(milliseconds: 50)).then((_) => stopped = true);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(stopped, isFalse, reason: 'stop does not return with cleanup still pending');
    // Still open for the job that is writing: a query works and the lock holds.
    expect(await hub.db.select(hub.db.households).get(), isNotEmpty);
    await expectLater(DearthHub.start(cfg, listen: false), throwsA(isA<StateError>()));

    held.release();
    await stopping;
    expect(stopped, isTrue);
    // Cleanup completed before stop returned: the database is closed and the
    // data directory is free for the next Hub start.
    await expectLater(hub.db.select(hub.db.households).get(), throwsA(isA<StateError>()));
    final second = await DearthHub.start(cfg, listen: false);
    await second.stop();
  });

  test('HUB-2: stop asks a StoppableJob to cancel, waits for it, and releases resources', () async {
    final data = p.join(dir.path, 'data');
    final cfg = _config(data);
    final hub = await DearthHub.start(cfg, listen: false);
    final job = _StoppableHeldJob();
    hub.context.scheduler.register(job);
    hub.context.scheduler.runNow(job.id, delay: Duration.zero);
    await job.started;

    await hub.stop().timeout(const Duration(seconds: 5));
    expect(job.stopped, isTrue, reason: 'the scheduler asks every StoppableJob to stop');
    await expectLater(hub.db.select(hub.db.households).get(), throwsA(isA<StateError>()));
    final second = await DearthHub.start(cfg, listen: false);
    await second.stop();
  });

  test('stop is idempotent and closes both fetchers/resources cleanly', () async {
    final cfg = _config(p.join(dir.path, 'data'));
    final hub = await DearthHub.start(cfg, listen: false);
    await Future.wait([hub.stop(), hub.stop()]);
    await hub.stop();
    await expectLater(hub.db.select(hub.db.households).get(), throwsA(isA<StateError>()));
  });

  test('HUB-2: stop force-closes a stalled request body after a bounded grace and releases the database', () async {
    final cfg = _config(p.join(dir.path, 'data'));
    final hub = await DearthHub.start(cfg);
    final httpClient = HttpClient();
    try {
      // Unauthenticated client sends headers and part of a body, then stops:
      // the handler waits in readJson forever without a bounded drain.
      // ignore: close_sinks -- intentionally left open to pin the handler
      final request = await httpClient.openUrl('POST', Uri.parse('http://127.0.0.1:${hub.port}/api/pair/start'));
      request.headers.contentType = ContentType.json;
      request.contentLength = 4096;
      request.add(utf8.encode('{"name":'));
      await request.flush();
      await _until(() => hub.activeRequests > 0);

      final stopFuture = hub.stop(idleLimit: const Duration(milliseconds: 50), forceGrace: const Duration(milliseconds: 150));
      await stopFuture.timeout(const Duration(seconds: 5));
      expect(hub.activeRequests, 0);
      await expectLater(hub.db.select(hub.db.households).get(), throwsA(isA<StateError>()));
      final second = await DearthHub.start(cfg, listen: false);
      await second.stop();
    } finally {
      httpClient.close(force: true);
    }
  });

  test('HUB-2: stop waits for an in-flight admin upload handler before closing the database or fetchers', () async {
    final cfg = _config(p.join(dir.path, 'data'));
    final client = _TrackingClient();
    final hub = await DearthHub.start(cfg, fetcher: Fetcher(client: client));
    final httpClient = HttpClient();
    var stopping = false;
    Future<void>? stopFuture;
    try {
      final bytes = utf8.encode('a slow admin upload that must finish before the database closes');
      final sha = crypto.sha256.convert(bytes).toString();
      final request = await httpClient.openUrl('PUT', Uri.parse('http://127.0.0.1:${hub.port}/api/admin/blobs/$sha'));
      request.headers.set('x-dearth-admin', 'test-admin');
      request.headers.contentType = ContentType.binary;
      request.contentLength = bytes.length;
      request.add(bytes.sublist(0, 10));
      await request.flush();
      await _until(() => hub.activeRequests > 0);

      var stopped = false;
      stopping = true;
      stopFuture = hub.stop(idleLimit: const Duration(milliseconds: 50)).then((_) => stopped = true);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(stopped, isFalse, reason: 'stop waits for the in-flight upload handler');
      expect(await hub.db.select(hub.db.households).get(), isNotEmpty, reason: 'the database stays open for the handler');
      expect(client.closed, isFalse, reason: 'fetchers stay open for the handler');

      request.add(bytes.sublist(10));
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      expect(response.statusCode, 200, reason: body);
      expect(body, contains(sha));
      await stopFuture.timeout(const Duration(seconds: 5));
      expect(stopped, isTrue);
      expect(client.closed, isTrue);
      await expectLater(hub.db.select(hub.db.households).get(), throwsA(isA<StateError>()));
    } finally {
      httpClient.close(force: true);
      if (stopping) {
        try {
          await stopFuture?.timeout(const Duration(seconds: 5));
        } on Object {
          // The assertions above already report the failure.
        }
      } else {
        await hub.stop(idleLimit: const Duration(milliseconds: 50)).timeout(const Duration(seconds: 5));
      }
    }
  });

  test('HUB-2: a held handler keeps the database and fetchers open until it completes, even past the force grace', () async {
    final cfg = _config(p.join(dir.path, 'data'));
    final client = _BlockingClient();
    final hub = await DearthHub.start(cfg, fetcher: Fetcher(client: client));
    final httpClient = HttpClient();
    var stopping = false;
    Future<void>? stopFuture;
    try {
      final code = await hub.context.auth.enroll(name: 'Kitchen');
      final claimed = await hub.context.auth.claim(code);
      final token = claimed.token!;
      final request = await httpClient.getUrl(Uri.parse('http://127.0.0.1:${hub.port}/api/img?u=${Uri.encodeQueryComponent('https://example.com/pic.jpg')}'));
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final responseFuture = request.close();
      await client.entered.future.timeout(const Duration(seconds: 5));

      var stopped = false;
      stopping = true;
      stopFuture = hub.stop(idleLimit: const Duration(milliseconds: 50), forceGrace: const Duration(milliseconds: 150)).then((_) => stopped = true);
      // Past idleLimit + two forceGrace windows: the handler read its (empty)
      // body, so the connection must NOT be force-closed and its DB/fetchers
      // must stay alive until it finishes.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(stopped, isFalse);
      expect(client.closed, isFalse, reason: 'fetchers stay open for the held handler');
      expect(await hub.db.select(hub.db.households).get(), isNotEmpty, reason: 'database stays open for the held handler');

      client.release.complete();
      final response = await responseFuture.timeout(const Duration(seconds: 5));
      expect(response.statusCode, 200);
      await response.drain<void>();
      await stopFuture.timeout(const Duration(seconds: 5));
      expect(stopped, isTrue);
      expect(client.closed, isTrue);
      await expectLater(hub.db.select(hub.db.households).get(), throwsA(isA<StateError>()));
    } finally {
      if (!client.release.isCompleted) client.release.complete();
      httpClient.close(force: true);
      if (stopping) {
        try {
          await stopFuture?.timeout(const Duration(seconds: 5));
        } on Object {
          // The assertions above already report the failure.
        }
      } else {
        await hub.stop(idleLimit: const Duration(milliseconds: 50)).timeout(const Duration(seconds: 5));
      }
    }
  });

  test('HUB-2: stop aborts a stalled request body without killing a concurrent legitimate upload', () async {
    final cfg = _config(p.join(dir.path, 'data'));
    final hub = await DearthHub.start(cfg);
    final httpClient = HttpClient();
    var stopping = false;
    Future<void>? stopFuture;
    try {
      // One unauthenticated request stalls in its body.
      // ignore: close_sinks -- intentionally left open to pin the handler
      final stalled = await httpClient.openUrl('POST', Uri.parse('http://127.0.0.1:${hub.port}/api/pair/start'));
      stalled.headers.contentType = ContentType.json;
      stalled.contentLength = 4096;
      stalled.add(utf8.encode('{"name":'));
      await stalled.flush();
      await _until(() => hub.activeRequests > 0);

      // A legitimate admin upload is underway on another connection.
      final bytes = utf8.encode('a legitimate admin upload that must finish before the database closes');
      final sha = crypto.sha256.convert(bytes).toString();
      final upload = await httpClient.openUrl('PUT', Uri.parse('http://127.0.0.1:${hub.port}/api/admin/blobs/$sha'));
      upload.headers.set('x-dearth-admin', 'test-admin');
      upload.headers.contentType = ContentType.binary;
      upload.contentLength = bytes.length;
      upload.add(bytes.sublist(0, 10));
      await upload.flush();
      await _until(() => hub.activeRequests >= 2);

      var stopped = false;
      stopping = true;
      stopFuture = hub.stop(idleLimit: const Duration(milliseconds: 50), forceGrace: const Duration(milliseconds: 150)).then((_) => stopped = true);
      // The stalled connection is aborted; the upload handler is still active.
      await _until(() => hub.activeRequests == 1);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(stopped, isFalse, reason: 'stop waits for the legitimate upload');
      expect(await hub.db.select(hub.db.households).get(), isNotEmpty, reason: 'database stays open for the upload');

      upload.add(bytes.sublist(10));
      final response = await upload.close();
      final body = await response.transform(utf8.decoder).join();
      expect(response.statusCode, 200, reason: body);
      expect(body, contains(sha));
      await stopFuture.timeout(const Duration(seconds: 5));
      expect(stopped, isTrue);
      await expectLater(hub.db.select(hub.db.households).get(), throwsA(isA<StateError>()));
    } finally {
      httpClient.close(force: true);
      if (stopping) {
        try {
          await stopFuture?.timeout(const Duration(seconds: 5));
        } on Object {
          // The assertions above already report the failure.
        }
      } else {
        await hub.stop(idleLimit: const Duration(milliseconds: 50)).timeout(const Duration(seconds: 5));
      }
    }
  });
}
