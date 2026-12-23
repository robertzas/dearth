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
}
