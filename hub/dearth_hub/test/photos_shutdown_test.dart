import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart' show BooleanExpressionOperators, driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

Future<void> _until(FutureOr<bool> Function() done) async {
  final watch = Stopwatch()..start();
  while (!await done()) {
    if (watch.elapsed > const Duration(seconds: 10)) fail('it never happened');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;

  setUp(() async => dir = Directory.systemTemp.createTempSync('dearth-photos-shutdown-test'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('HUB-2: stopping mid-batch keeps the picker session and the next run imports the rest', () async {
    final data = p.join(dir.path, 'data');
    final picks = {
      's1': [for (var i = 0; i < 10; i++) 'p$i'],
    };
    final asked = <http.Request>[];
    final gate = Completer<void>();
    final threeStarted = Completer<void>();
    var downloads = 0;
    const jsonHeaders = {'content-type': 'application/json'};
    final fetcher = Fetcher(
      maxRetries: 0,
      sleep: (_) async {},
      client: MockClient((req) async {
        asked.add(req);
        final path = req.url.path;
        http.Response json(Object body) => http.Response(jsonEncode(body), 200, headers: jsonHeaders);
        if (req.url.host == 'photos.test') {
          downloads++;
          if (downloads >= 3 && !threeStarted.isCompleted) threeStarted.complete();
          await gate.future;
          return http.Response.bytes([0xFF, 0xD8, ...utf8.encode(path)], 200, headers: {'content-type': 'image/jpeg'});
        }
        if (path.startsWith('/v1/sessions/')) {
          final id = path.split('/').last;
          if (req.method == 'DELETE') return json(const <String, Object?>{});
          return json({'id': id, 'mediaItemsSet': picks[id] != null, 'pollingConfig': {'pollInterval': '0.05s'}});
        }
        if (path == '/v1/mediaItems') {
          final id = req.url.queryParameters['sessionId']!;
          return json({
            'mediaItems': [
              for (final photo in picks[id] ?? const <String>[])
                {
                  'id': photo,
                  'type': 'PHOTO',
                  'createTime': '2024-07-04T12:00:00Z',
                  'mediaFile': {'baseUrl': 'https://photos.test/$photo'},
                },
            ],
          });
        }
        return http.Response('no route ${req.method} ${req.url}', 404);
      }),
    );
    Future<DearthHub> startHub() => DearthHub.start(
          HubConfig(
            dataDir: data,
            secretKey: 'a' * 64,
            port: 0,
            host: '127.0.0.1',
            fakeProviders: true,
            adminPassword: 'test-admin',
            jobsEnabled: false,
            useVips: false,
          ),
          fetcher: fetcher,
        );

    final hub1 = await startHub();
    late String source;
    try {
      await hub1.context.vault.putJson('${SecretIds.googleAccountPrefix}a@example.com', {
        'email': 'a@example.com',
        'tokens': OAuthTokens(
          accessToken: 'tok-a',
          refreshToken: 'refresh',
          expiresAtMs: DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch,
        ).toJson(),
      });
      source = await hub1.context.kernel.create('photo_sources', {
        'kind': 'google',
        'name': 'Google Photos',
        'config': const <String, Object?>{},
        'enabled': true,
      });
      await changePickerSessions(hub1.context.jobs, source, add: 's1', account: 'a@example.com');

      final run = hub1.context.scheduler.runAndWait('photos');
      await threeStarted.future.timeout(const Duration(seconds: 10));
      final stopping = hub1.stop();
      gate.complete();
      await run;
      await stopping;
    } finally {
      if (!gate.isCompleted) gate.complete();
      await hub1.stop();
    }
    expect(asked.where((r) => r.method == 'DELETE'), isEmpty, reason: 'shutdown does not close or delete the Google session');
    final downloaded = asked.where((r) => r.url.host == 'photos.test').length;
    expect(downloaded, 3, reason: 'only the three in-flight downloads finished');

    final hub2 = await startHub();
    try {
      expect(await pickerSessions(hub2.context.jobs, source), ['s1'], reason: 'the open picker session is kept in Hub state');
      final before = await (hub2.db.select(hub2.db.photoItems)..where((t) => t.sourceId.equals(source) & t.deleted.equals(false))).get();
      expect(before, hasLength(3), reason: 'the photos fetched before shutdown were saved');

      await hub2.context.scheduler.runAndWait('photos');
      final after = await (hub2.db.select(hub2.db.photoItems)..where((t) => t.sourceId.equals(source) & t.deleted.equals(false))).get();
      expect(after.map((i) => i.remoteId), unorderedEquals([for (var i = 0; i < 10; i++) 'p$i']));
      expect(await pickerSessions(hub2.context.jobs, source), isEmpty, reason: 'a complete run closes the picker session');
      await _until(() => asked.where((r) => r.method == 'DELETE').isNotEmpty);
      expect(asked.where((r) => r.method == 'DELETE').map((r) => r.url.path), ['/v1/sessions/s1']);
      final row = await (hub2.db.select(hub2.db.photoSources)..where((t) => t.id.equals(source))).getSingle();
      expect(row.status, startsWith('ok'));
    } finally {
      await hub2.stop();
    }
  });

  test('M9: Hub shutdown interrupts Amazon album pagination instead of waiting for it to end', () async {
    final data = p.join(dir.path, 'data');
    final asked = <http.Request>[];
    final twoPages = Completer<void>();
    var pages = 0;
    const jsonHeaders = {'content-type': 'application/json'};
    final fetcher = Fetcher(
      maxRetries: 0,
      sleep: (_) async {},
      client: MockClient((req) async {
        asked.add(req);
        final path = req.url.path;
        http.Response json(Object body) => http.Response(jsonEncode(body), 200, headers: jsonHeaders);
        if (path.contains('/photosGroups/shares/')) return json({'name': 'Family'});
        if (path.contains('/search/groups/')) {
          final offset = req.url.queryParameters['offset']!;
          pages++;
          if (pages == 2 && !twoPages.isCompleted) twoPages.complete();
          return json({
            'data': [
              {
                'id': 'p$offset',
                'ownerId': 'O1',
                'kind': 'FILE',
                'contentProperties': {'contentType': 'image/jpeg', 'image': {'width': 1, 'height': 1}},
              },
            ],
          });
        }
        return http.Response('no route ${req.method} ${req.url}', 404);
      }),
    );
    final hub = await DearthHub.start(
      HubConfig(
        dataDir: data,
        secretKey: 'a' * 64,
        port: 0,
        host: '127.0.0.1',
        adminPassword: 'test-admin',
        jobsEnabled: false,
        useVips: false,
      ),
      fetcher: fetcher,
    );
    try {
      await hub.context.kernel.create('photo_sources', {
        'kind': 'amazon',
        'config': {'shareUrl': 'https://www.amazon.com/photos/shared/GrOuPiD1234567890ab.SeCrEtToKeN987'},
        'enabled': true,
      });
      final run = hub.context.scheduler.runAndWait('photos');
      await twoPages.future.timeout(const Duration(seconds: 5));
      final stopping = hub.stop();
      await stopping.timeout(const Duration(seconds: 5));
      await run.timeout(const Duration(seconds: 5));
      final countAtStop = pages;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(pages, countAtStop, reason: 'pagination stopped between pages');
      expect(countAtStop, lessThan(10));
    } finally {
      await hub.stop().timeout(const Duration(seconds: 2), onTimeout: () {});
    }
  });
}
