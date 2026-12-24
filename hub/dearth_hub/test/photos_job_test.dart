import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show Fetcher, OAuthTokens;
import 'package:drift/drift.dart' show BooleanExpressionOperators, driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Notes each folder opened on this isolate. Overrides belong to a zone, so
/// work done in another isolate goes unnoticed.
final class _FoldersOpened extends IOOverrides {
  final paths = <String>[];

  @override
  Directory createDirectory(String path) {
    paths.add(path);
    return super.createDirectory(path);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late Directory photos;
  late DearthHub hub;

  /// How many photos each write told the displays about.
  late List<int> writes;

  Future<void> start({Fetcher? fetcher}) async {
    hub = await DearthHub.start(
      HubConfig(
        dataDir: p.join(dir.path, 'data'),
        secretKey: 'a' * 64,
        port: 0,
        host: '127.0.0.1',
        adminPassword: 'test-admin',
        jobsEnabled: false,
        useVips: false,
        photoDirs: [photos.path],
      ),
      inMemory: true,
      fetcher: fetcher,
    );
    writes = [];
    hub.context.kernel.addListener((ops, _) {
      final n = ops.where((o) => o.op.table == 'photo_items').length;
      if (n > 0) writes.add(n);
    });
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-photos-test');
    photos = await Directory(p.join(dir.path, 'photos')).create();
  });

  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  File photo(int i) => File(p.join(photos.path, 'trip', '$i.jpg'));
  void addPhotos(int n) {
    for (var i = 0; i < n; i++) {
      photo(i)
        ..createSync(recursive: true)
        ..writeAsBytesSync([0xFF, 0xD8, i]);
    }
  }

  Future<String> addFolder([String? path]) =>
      hub.context.kernel.create('photo_sources', {'kind': 'folder', 'name': 'NAS', 'config': {'path': path ?? photos.path}, 'enabled': true});
  Future<void> run() => hub.context.scheduler.runAndWait('photos');
  Future<List<PhotoItem>> live(String source) =>
      (hub.db.select(hub.db.photoItems)..where((t) => t.sourceId.equals(source) & t.deleted.equals(false))).get();
  Future<String?> status(String source) async =>
      (await (hub.db.select(hub.db.photoSources)..where((t) => t.id.equals(source))).getSingle()).status;

  test('§13.5 new photos reach the displays 25 to a write, and the ones that left in one', () async {
    await start();
    addPhotos(60);
    final nas = await addFolder();
    await run();
    expect(await live(nas), hasLength(60));
    expect(writes, [25, 25, 10]);

    writes.clear();
    for (var i = 1; i < 60; i++) {
      photo(i).deleteSync();
    }
    await run();
    expect((await live(nas)).map((i) => i.remoteId), [p.join('trip', '0.jpg')]);
    expect(writes, [59]);

    writes.clear();
    await run();
    expect(writes, isEmpty, reason: 'nothing came and nothing left');
  });

  test('§13.5.1 photos fetched before the service refused are kept, short of a full write', () async {
    const json = {'content-type': 'application/json'};
    var thumbs = 0;
    final amazon = MockClient((req) async {
      final path = req.url.path;
      if (path.contains('/photosGroups/shares/')) return http.Response(jsonEncode({'name': 'Family'}), 200, headers: json);
      if (path.contains('/search/groups/')) {
        return http.Response(jsonEncode({
          'count': 40,
          'data': [
            if (req.url.queryParameters['offset'] == '0')
              for (var i = 0; i < 40; i++) {'id': 'p$i', 'ownerId': 'O1', 'kind': 'FILE', 'contentProperties': {'contentType': 'image/jpeg', 'image': {'width': 1, 'height': 1}}},
          ],
        }), 200, headers: json);
      }
      return ++thumbs > 10 ? http.Response('', 503) : http.Response.bytes([0xFF, 0xD8, thumbs], 200, headers: {'content-type': 'image/jpeg'});
    });
    await start(fetcher: Fetcher(client: amazon, sleep: (_) async {}));
    final album = await hub.context.kernel.create('photo_sources', {
      'kind': 'amazon',
      'config': {'shareUrl': 'https://www.amazon.com/photos/shared/GrOuPiD1234567890ab.SeCrEtToKeN987'},
      'enabled': true,
    });
    await run();
    expect(await status(album), startsWith('paused'));
    expect(await live(album), hasLength(10));
    expect(writes, [10]);
  });

  test("§13.5.4 a folder is scanned off the Hub's own thread, and a missing one says so", () async {
    await start();
    addPhotos(3);
    File(p.join(photos.path, 'notes.txt')).writeAsStringSync('not a picture');
    File(p.join(photos.path, '.trash', 'old.jpg'))
      ..createSync(recursive: true)
      ..writeAsBytesSync([0xFF, 0xD8]);
    final taken = DateTime.utc(2024, 7, 4, 12);
    photo(0).setLastModifiedSync(taken);
    final nas = await addFolder();
    final gone = await addFolder(p.join(photos.path, 'gone'));

    final opened = _FoldersOpened();
    await IOOverrides.runWithIOOverrides(run, opened);
    expect(opened.paths.where((d) => p.equals(d, photos.path) || p.isWithin(photos.path, d)), isEmpty, reason: 'a slow NAS would hold up sync and every page');

    final items = await live(nas);
    expect(items.map((i) => i.remoteId), unorderedEquals([for (var i = 0; i < 3; i++) p.join('trip', '$i.jpg')]));
    expect(items.firstWhere((i) => i.remoteId == p.join('trip', '0.jpg')).takenMs, taken.millisecondsSinceEpoch);
    expect(await status(gone), contains('Folder not found'));
  });

  test("§13.5.4 a share that isn't mounted keeps its photos, and says so until it's back", () async {
    await start();
    addPhotos(3);
    final share = p.join(photos.path, 'trip');
    final nas = await addFolder(share);
    await run();
    final before = await live(nas);
    expect(before, hasLength(3));
    await hub.context.kernel.write([hub.context.kernel.mutator.makeOp('photo_items', before.first.id, const {'favorite': true})]);

    // Another folder is still coming in, so a catch-up run follows.
    final other = Directory(p.join(photos.path, 'other'))..createSync();
    for (var i = 0; i < 151; i++) {
      File(p.join(other.path, '$i.jpg')).writeAsBytesSync([0xFF, 0xD8, 1, i]);
    }
    final big = await addFolder(other.path);
    final away = await Directory(share).rename(p.join(dir.path, 'away'));
    Directory(share).createSync();
    for (final (kind, count) in [('hourly', 150), ('catch-up', 151)]) {
      await run();
      expect(await live(big), hasLength(count), reason: '$kind run');
      expect(await live(nas), hasLength(3), reason: '$kind run');
      expect(await status(nas), allOf(startsWith('error'), contains('not mounted')), reason: '$kind run');
    }

    Directory(share).deleteSync();
    await away.rename(share);
    writes.clear();
    await run();
    expect(await status(nas), 'ok');
    expect(writes, isEmpty, reason: 'nothing left, so nothing comes back as new');
    expect((await live(nas)).where((i) => i.favorite).map((i) => i.id), [before.first.id]);
  });

  test('FR-PHO-07: a photo that leaves its source and comes back is still a favorite, or hidden', () async {
    await start();
    addPhotos(3);
    final nas = await addFolder();
    await run();
    final ids = {for (final i in await live(nas)) i.remoteId: i.id};
    final kernel = hub.context.kernel;
    await kernel.write([
      kernel.mutator.makeOp('photo_items', ids[p.join('trip', '0.jpg')]!, const {'favorite': true}),
      kernel.mutator.makeOp('photo_items', ids[p.join('trip', '1.jpg')]!, const {'hidden': true}),
    ]);

    final kept = [photo(0).readAsBytesSync(), photo(1).readAsBytesSync()];
    photo(0).deleteSync();
    photo(1).deleteSync();
    await run();
    expect(await live(nas), hasLength(1));

    photo(0).writeAsBytesSync(kept[0]);
    photo(1).writeAsBytesSync(kept[1]);
    await run();
    final back = {for (final i in await live(nas)) i.id: i};
    expect(back, hasLength(3));
    expect(back.values.where((i) => i.favorite).map((i) => i.id), [ids[p.join('trip', '0.jpg')]]);
    expect(back.values.where((i) => i.hidden).map((i) => i.id), [ids[p.join('trip', '1.jpg')]]);
  });

  group('from a service', () {
    const json = {'content-type': 'application/json'};
    late List<http.Request> asked;

    /// Answers each `METHOD /path` with JSON; every other address is a picture.
    Fetcher service(Map<String, Object? Function(http.Request)> routes) => Fetcher(
          maxRetries: 0,
          sleep: (_) async {},
          client: MockClient((req) async {
            asked.add(req);
            final route = routes['${req.method} ${req.url.path}'];
            if (route != null) return http.Response(jsonEncode(route(req)), 200, headers: json);
            return http.Response.bytes([0xFF, 0xD8, ...utf8.encode(req.url.path)], 200, headers: {'content-type': 'image/jpeg'});
          }),
        );

    setUp(() => asked = []);

    Map<String, Object?> asset(String id, {String type = 'IMAGE', bool favorite = false}) =>
        {'id': id, 'type': type, 'isFavorite': favorite, 'exifInfo': {'city': 'Lake Dillon', 'state': 'Colorado', 'dateTimeOriginal': '2024-07-04T12:00:00.000Z'}};

    /// An Immich server added as a source; its key is kept apart from the config.
    Future<String> addImmich(Map<String, Object?> config, {bool withKey = true}) async {
      final id = await hub.context.kernel.create('photo_sources', {
        'kind': 'immich',
        'name': 'Immich',
        'config': {'url': 'https://immich.test/', ...config},
        'enabled': true,
      });
      if (withKey) await hub.context.vault.putJson('${SecretIds.immichPrefix}$id', {'apiKey': 'immich-key'});
      return id;
    }

    test('§13.5 Immich albums: their pictures come with the key, and one taken out of the album leaves', () async {
      var album = [asset('a1', favorite: true), asset('a2'), asset('film', type: 'VIDEO')];
      await start(fetcher: service({
        'GET /api/albums/trip': (_) => {'assets': album},
        'GET /api/albums/pets': (_) => {'assets': [asset('a3')]},
      }));
      final id = await addImmich({'albumIds': ['trip', 'pets']});
      await run();
      final items = {for (final i in await live(id)) i.remoteId: i};
      expect(items.keys, unorderedEquals(['a1', 'a2', 'a3']));
      expect((items['a1']!.favorite, items['a2']!.favorite), (true, false));
      expect(items['a1']!.location, 'Lake Dillon, Colorado');
      expect(items['a1']!.takenMs, DateTime.utc(2024, 7, 4, 12).millisecondsSinceEpoch);
      expect(asked, hasLength(5));
      expect(asked.map((r) => r.headers['x-api-key']), everyElement('immich-key'));

      album = [asset('a2')];
      await run();
      expect((await live(id)).map((i) => i.remoteId), unorderedEquals(['a2', 'a3']));
    });

    test('§13.5 Immich without albums: a random sample adds to the photos there are, with the memories of the day', () async {
      var sample = [asset('a1'), asset('a2')];
      Object? wanted;
      await start(fetcher: service({
        'POST /api/search/random': (r) {
          wanted = jsonDecode(r.body);
          return sample;
        },
        'GET /api/memories': (_) => [
              {'assets': [asset('m1')]},
            ],
      }));
      final id = await addImmich({'poolSize': 50, 'favorites': true, 'memories': true});
      await run();
      expect(wanted, allOf(containsPair('size', 50), containsPair('isFavorite', true)));
      expect((await live(id)).map((i) => i.remoteId), unorderedEquals(['a1', 'a2', 'm1']));

      sample = [asset('a3')];
      await run();
      expect((await live(id)).map((i) => i.remoteId), unorderedEquals(['a1', 'a2', 'a3', 'm1']), reason: 'not in this sample is not gone');
    });

    test('§13.5 Immich without its key says so and asks nothing', () async {
      await start(fetcher: service(const {}));
      final id = await addImmich({'albumIds': ['trip']}, withKey: false);
      await run();
      expect(await status(id), 'error · Immich API key missing');
      expect(asked, isEmpty);
    });

    test('§13.5 Google picker: nothing until the family has picked, then every page of it, once, and the photos stay', () async {
      var picked = false;
      Map<String, Object?> item(String id, {String type = 'PHOTO'}) =>
          {'id': id, 'type': type, 'createTime': '2024-07-04T12:00:00Z', 'mediaFile': {'baseUrl': 'https://photos.test/$id'}};
      await start(fetcher: service({
        'GET /v1/sessions/s1': (_) => {'id': 's1', 'mediaItemsSet': picked},
        'DELETE /v1/sessions/s1': (_) => const <String, Object?>{},
        'GET /v1/mediaItems': (r) => r.url.queryParameters['pageToken'] == null
            ? {'mediaItems': [item('p1'), item('film', type: 'VIDEO')], 'nextPageToken': 'two'}
            : {'mediaItems': [item('p2')]},
      }));
      await hub.context.vault.putJson('${SecretIds.googleAccountPrefix}a@example.com', {
        'email': 'a@example.com',
        'tokens': OAuthTokens(accessToken: 'tok', refreshToken: 'refresh', expiresAtMs: DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch).toJson(),
      });
      final id = await hub.context.kernel.create('photo_sources', {'kind': 'google', 'name': 'Google Photos', 'config': const <String, Object?>{}, 'enabled': true});
      await hub.context.jobs.write('gpicker:$id', data: {'sessionId': 's1'});
      await run();
      expect(await live(id), isEmpty);
      expect(asked.map((r) => r.url.path), ['/v1/sessions/s1']);

      picked = true;
      await run();
      expect((await live(id)).map((i) => i.remoteId), unorderedEquals(['p1', 'p2']));
      expect(asked.map((r) => r.headers['Authorization']), everyElement('Bearer tok'));
      expect(asked.where((r) => r.method == 'DELETE').map((r) => r.url.path), ['/v1/sessions/s1']);

      asked.clear();
      await run();
      expect(asked, isEmpty, reason: 'the session is used up');
      expect(await live(id), hasLength(2));
    });
  });
}
