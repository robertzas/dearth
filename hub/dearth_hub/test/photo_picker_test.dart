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

const _admin = {'x-dearth-admin': 'test-admin'};

const _jsonHeaders = {'content-type': 'application/json'};

Future<void> _until(FutureOr<bool> Function() done, {String reason = 'it never happened'}) async {
  final watch = Stopwatch()..start();
  while (!await done()) {
    if (watch.elapsed > const Duration(seconds: 10)) fail(reason);
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late DearthHub hub;
  late List<http.Request> asked;
  late Map<String, List<String>?> picks;
  late int sessionGets;
  var sessionCounter = 0;

  Future<void> start() async {
    asked = [];
    picks = {};
    sessionGets = 0;
    sessionCounter = 0;
    final fetcher = Fetcher(
      maxRetries: 0,
      sleep: (_) async {},
      client: MockClient((req) async {
        asked.add(req);
        final path = req.url.path;
        http.Response json(Object body) => http.Response(jsonEncode(body), 200, headers: _jsonHeaders);
        if (req.url.host == 'photos.test') {
          final id = path.substring(1).split('=').first;
          return http.Response.bytes([0xFF, 0xD8, ...utf8.encode(id)], 200, headers: {'content-type': 'image/jpeg'});
        }
        if (path == '/v1/sessions' && req.method == 'POST') {
          final id = 's${++sessionCounter}';
          return json({
            'id': id,
            'pickerUri': 'https://photos.google.test/pick/$id',
            'mediaItemsSet': false,
            'pollingConfig': {'pollInterval': '0.05s'},
          });
        }
        if (path.startsWith('/v1/sessions/')) {
          final id = path.split('/').last;
          if (req.method == 'DELETE') return json(const <String, Object?>{});
          sessionGets++;
          return json({
            'id': id,
            'mediaItemsSet': picks[id] != null,
            'pollingConfig': {'pollInterval': '0.05s'},
          });
        }
        if (path == '/v1/mediaItems') {
          final id = req.url.queryParameters['sessionId']!;
          final all = picks[id] ?? const <String>[];
          return json({
            'mediaItems': [
              for (final photo in all)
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
    hub = await DearthHub.start(
      HubConfig(
        dataDir: p.join(dir.path, 'data'),
        secretKey: 'a' * 64,
        port: 0,
        host: '127.0.0.1',
        fakeProviders: true,
        adminPassword: 'test-admin',
        jobsEnabled: false,
        useVips: false,
      ),
      inMemory: true,
      fetcher: fetcher,
    );
  }

  Future<void> addAccount(String email, String token) => hub.context.vault.putJson('${SecretIds.googleAccountPrefix}$email', {
        'email': email,
        'tokens': OAuthTokens(
          accessToken: token,
          refreshToken: 'refresh',
          expiresAtMs: DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch,
        ).toJson(),
      });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-photo-picker-test');
    await start();
  });
  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  test('HUB-17: a picker session polls with its stored Google account even when accounts are reordered', () async {
    await addAccount('b@example.com', 'tok-b');
    await addAccount('a@example.com', 'tok-a');
    final source = await hub.context.kernel.create('photo_sources', {
      'kind': 'google',
      'name': 'Google Photos',
      'config': const <String, Object?>{},
      'enabled': true,
    });
    picks['s1'] = ['p1'];
    await changePickerSessions(hub.context.jobs, source, add: 's1', account: 'a@example.com');

    await hub.context.scheduler.runAndWait('photos');
    expect(asked.map((r) => r.url.host), contains('photos.test'));
    expect(
      asked.where((r) => r.url.path.startsWith('/v1/')).map((r) => r.headers['Authorization']),
      everyElement('Bearer tok-a'),
      reason: 'the stored account is used, not googleAccounts().firstOrNull (b)',
    );
    final live = await (hub.db.select(hub.db.photoItems)..where((t) => t.sourceId.equals(source) & t.deleted.equals(false))).get();
    expect(live.map((i) => i.remoteId), ['p1']);
  });

  test('HUB-17: a picker session whose Google account was removed is dropped without polling another account', () async {
    await addAccount('b@example.com', 'tok-b');
    await addAccount('a@example.com', 'tok-a');
    final source = await hub.context.kernel.create('photo_sources', {
      'kind': 'google',
      'name': 'Google Photos',
      'config': const <String, Object?>{},
      'enabled': true,
    });
    picks['s1'] = ['p1'];
    await changePickerSessions(hub.context.jobs, source, add: 's1', account: 'a@example.com');
    await hub.context.vault.remove('${SecretIds.googleAccountPrefix}a@example.com');
    asked.clear();
    await hub.context.scheduler.runAndWait('photos');
    expect(asked.where((r) => r.url.path.startsWith('/v1/')), isEmpty, reason: 'the deleted account does not fall back to b');
    expect(await pickerSessions(hub.context.jobs, source), isEmpty, reason: 'the orphaned session is forgotten');
  });

  test('HUB-17: deleting a photo source cancels its picker poll timer', () async {
    await addAccount('a@example.com', 'tok-a');
    final res = await http.post(
      Uri.parse('http://127.0.0.1:${hub.port}/api/admin/photos/sources'),
      headers: {..._admin, 'content-type': 'application/json'},
      body: jsonEncode({'kind': 'google', 'name': 'Google Photos'}),
    );
    expect(res.statusCode, 200, reason: res.body);
    final source = (jsonDecode(res.body) as Map<String, Object?>)['id']! as String;
    await _until(() => sessionGets >= 1, reason: 'the poll is running');

    final removed = await http.delete(Uri.parse('http://127.0.0.1:${hub.port}/api/admin/photos/sources/$source'), headers: _admin);
    expect(removed.statusCode, 200);
    final afterCancel = sessionGets;
    // Cancellation is synchronous in the delete handler. Poll the counter for
    // a few poll intervals to observe that no timer fires afterwards.
    final watch = Stopwatch()..start();
    while (watch.elapsed < const Duration(milliseconds: 200)) {
      expect(sessionGets, afterCancel, reason: 'no further session polls after the source is deleted');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });

  test('HUB-17: stopping the Hub cancels all picker polls', () async {
    await addAccount('a@example.com', 'tok-a');
    final res = await http.post(
      Uri.parse('http://127.0.0.1:${hub.port}/api/admin/photos/sources'),
      headers: {..._admin, 'content-type': 'application/json'},
      body: jsonEncode({'kind': 'google', 'name': 'Google Photos'}),
    );
    expect(res.statusCode, 200, reason: res.body);
    await _until(() => sessionGets >= 1);
    await hub.stop();
    final afterStop = sessionGets;
    final watch = Stopwatch()..start();
    while (watch.elapsed < const Duration(milliseconds: 200)) {
      expect(sessionGets, afterStop, reason: 'no timer remains after Hub stop');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
}
