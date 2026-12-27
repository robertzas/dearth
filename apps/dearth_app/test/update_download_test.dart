import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dearth_app/core/update/download.dart';
import 'package:dearth_app/core/update/updater.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A streaming HTTP client whose response body is [stream]: lets tests hold
/// the body open without sleeping or racing the event loop.
class _StalledStreamClient extends http.BaseClient {
  _StalledStreamClient(this.stream, {this.contentLength});
  final Stream<List<int>> stream;
  final int? contentLength;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async => http.StreamedResponse(stream, 200, contentLength: contentLength);
}

AppRelease _release(List<int> bytes, {String? digest, int? size}) => AppRelease(
      tag: 'v0.1.98',
      version: const AppVersion(0, 1, 98),
      apkUrl: Uri.parse('https://example.test/dearth.apk'),
      size: size ?? bytes.length,
      sha256: digest ?? sha256.convert(bytes).toString(),
    );

void main() {
  group('CI-5: the updater verifies every APK', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('update-test'));
    tearDown(() => dir.delete(recursive: true));

    test('checksum matches: the verified APK is written and older cache files removed', () async {
      final bytes = utf8.encode('apk bytes');
      final stale = File('${dir.path}/updates/old.apk');
      await stale.parent.create(recursive: true);
      await stale.writeAsString('old');
      final downloader = UpdateDownloader(
        client: MockClient((req) async => http.Response.bytes(bytes, 200, headers: {'content-length': '${bytes.length}'})),
        directory: () async => dir,
      );
      final seen = <double>[];
      final file = await downloader.download(_release(bytes), onProgress: seen.add);
      expect(await file.readAsBytes(), bytes);
      expect(stale.existsSync(), isFalse);
      expect(seen.last, 1.0);
      expect(File('${file.path}.part').existsSync(), isFalse);
    });

    test('missing digest fails closed', () async {
      final bytes = utf8.encode('apk bytes');
      var requested = false;
      final downloader = UpdateDownloader(
        client: MockClient((req) async {
          requested = true;
          return http.Response.bytes(bytes, 200);
        }),
        directory: () async => dir,
      );
      await expectLater(downloader.download(_release(bytes, digest: '')), throwsFormatException);
      expect(requested, isFalse, reason: 'never download an unverified asset');
    });

    test('wrong checksum deletes the partial download and throws', () async {
      final bytes = utf8.encode('apk bytes');
      final downloader = UpdateDownloader(
        client: MockClient((req) async => http.Response.bytes(bytes, 200)),
        directory: () async => dir,
      );
      await expectLater(downloader.download(_release(bytes, digest: '0' * 64)), throwsFormatException);
      final left = Directory('${dir.path}/updates').listSync();
      expect(left, isEmpty);
    });

    test('a truncated stream is rejected', () async {
      final bytes = utf8.encode('apk bytes');
      final downloader = UpdateDownloader(
        client: MockClient((req) async => http.Response.bytes(bytes.sublist(0, 3), 200)),
        directory: () async => dir,
      );
      await expectLater(downloader.download(_release(bytes)), throwsFormatException);
      expect(Directory('${dir.path}/updates').listSync(), isEmpty);
    });

    test('a stalled connection times out before the download starts', () async {
      final bytes = utf8.encode('apk bytes');
      final pending = Completer<http.Response>();
      final slow = UpdateDownloader(
        client: MockClient((req) => pending.future),
        directory: () async => dir,
        connectTimeout: const Duration(milliseconds: 20),
      );
      await expectLater(slow.download(_release(bytes)), throwsA(isA<TimeoutException>()));
      expect(Directory('${dir.path}/updates').listSync(), isEmpty);
      pending.complete(http.Response.bytes(bytes, 200));
    });

    test('a stalled response stream hits the idle timeout and leaves nothing behind', () async {
      final bytes = utf8.encode('apk bytes');
      final controller = StreamController<List<int>>();
      final downloader = UpdateDownloader(
        client: _StalledStreamClient(controller.stream, contentLength: bytes.length),
        directory: () async => dir,
        idleTimeout: const Duration(milliseconds: 50),
      );
      try {
        await expectLater(downloader.download(_release(bytes)), throwsA(isA<TimeoutException>()));
        expect(Directory('${dir.path}/updates').listSync(), isEmpty);
      } finally {
        await controller.close();
      }
    });

    test('failed attempts persist across a restart; a successful upgrade is settled and cleaned', () async {
      final file = File('${dir.path}/update.json');
      final store = UpdateAttemptStore(() async => file);
      await store.save(attempt: const AppVersion(0, 1, 98), failed: {const AppVersion(0, 1, 97)});
      final reloaded = UpdateAttemptStore(() async => file);
      final failedAttempt = await reloaded.settle(const AppVersion(0, 1, 97), {});
      expect(failedAttempt.failedVersion, const AppVersion(0, 1, 98));
      expect(failedAttempt.failed, containsAll([const AppVersion(0, 1, 97), const AppVersion(0, 1, 98)]));

      await reloaded.save(attempt: const AppVersion(0, 1, 99), failed: failedAttempt.failed);
      final ok = await UpdateAttemptStore(() async => file).settle(const AppVersion(0, 1, 99), {});
      expect(ok.upgraded, isTrue);
      expect(ok.failedVersion, isNull);
      expect((await store.load()).attempt, isNull, reason: 'the settled attempt is cleared');
      expect((await store.load()).failed, contains(const AppVersion(0, 1, 98)));
    });
  });
}
