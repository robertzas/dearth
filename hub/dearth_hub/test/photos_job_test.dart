import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show Fetcher;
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
}
