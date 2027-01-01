import 'dart:async';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show Fetcher, ProviderException, catalogPhotoUrl;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Stands in for libvips, which CI doesn't have: it writes half of the
/// picture, waits for [finish], then writes the rest.
class _SlowVips {
  final Completer<void> halfway = Completer<void>();
  final Completer<void> finish = Completer<void>();
  int exitCode = 0;
  int made = 0;

  Future<ProcessResult> run(String executable, List<String> args) async {
    if (executable != 'vips' || args.first == '--version') return ProcessResult(0, 0, '', '');
    final out = File(args[2].split('[').first);
    // vips picks the format from the extension.
    expect(p.extension(out.path), args[2].contains('[') ? '.jpg' : '.v');
    made++;
    await out.writeAsString('half', flush: true);
    if (!halfway.isCompleted) halfway.complete();
    await finish.future;
    if (exitCode == 0) await out.writeAsString(' and half', mode: FileMode.append, flush: true);
    return ProcessResult(0, exitCode, '', '');
  }
}

/// A site whose pictures arrive when the test says so.
class _SlowSite {
  final Map<String, Completer<http.Response>> asked = {};
  int requests = 0;

  late final Fetcher fetcher = Fetcher(
    client: MockClient((req) {
      requests++;
      return (asked[req.url.path] = Completer()).future;
    }),
    maxRetries: 0,
  );

  Uri url(int i) => Uri.parse('https://food.example/$i');

  void answer(int i, {int status = 200}) =>
      asked['/$i']!.complete(http.Response.bytes([0xFF, 0xD8, i], status, headers: {'content-type': 'image/jpeg'}));
}

/// Database and file work takes real time, so waiting for the event queue
/// isn't enough.
Future<void> _until(bool Function() done) async {
  final watch = Stopwatch()..start();
  while (!done()) {
    if (watch.elapsed > const Duration(seconds: 10)) fail('waited 10 s for nothing');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// Long enough for anything that shouldn't start to have started.
Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 100));

void main() {
  late Directory dir;
  late DearthDb db;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-blobs-test');
    db = DearthDb(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  List<String> variants() => [for (final f in Directory(p.join(dir.path, 'v')).listSync()) p.basename(f.path)];

  for (final blur in [false, true]) {
    final what = blur ? 'blurred' : 'resized';

    test('SPEC §14.4: a $what picture asked for while it is being made is served whole', () async {
      final vips = _SlowVips();
      final blobs = BlobStore(db, dir.path, run: vips.run);
      final sha = (await blobs.put([1, 2, 3], mime: 'image/jpeg')).sha;
      Future<String> ask() async => (await blobs.variant(sha, width: 64, height: 64, blur: blur))!.readAsString();

      final first = ask();
      await vips.halfway.future;
      final second = ask();
      await pumpEventQueue();
      vips.finish.complete();
      expect(await Future.wait([first, second]), everyElement('half and half'));
      expect(await ask(), 'half and half');
      expect(vips.made, blur ? 2 : 1, reason: 'made once for everyone (a blur takes two steps)');
      expect(variants(), hasLength(1));
    });

    test('SPEC §14.4: a Hub stopped while a $what picture was being made makes it again', () async {
      final stopped = _SlowVips();
      final before = BlobStore(db, dir.path, run: stopped.run);
      final sha = (await before.put([1, 2, 3], mime: 'image/jpeg')).sha;
      unawaited(before.variant(sha, width: 64, height: 64, blur: blur));
      await stopped.halfway.future;
      expect(variants(), hasLength(1));

      final vips = _SlowVips()..finish.complete();
      final after = BlobStore(db, dir.path, run: vips.run);
      expect(variants(), isEmpty, reason: 'the half-written file goes at start');
      expect(await (await after.variant(sha, width: 64, height: 64, blur: blur))!.readAsString(), 'half and half');
      BlobStore(db, dir.path, run: vips.run);
      expect(variants(), hasLength(1), reason: 'a finished one stays');
    });

    test('a $what picture vips fails on is served as it came, and leaves nothing behind', () async {
      final vips = _SlowVips()
        ..exitCode = 1
        ..finish.complete();
      final blobs = BlobStore(db, dir.path, run: vips.run);
      final sha = (await blobs.put([1, 2, 3], mime: 'image/jpeg')).sha;
      expect(await (await blobs.variant(sha, width: 64, height: 64, blur: blur))!.readAsBytes(), [1, 2, 3]);
      expect(variants(), isEmpty);
    });
  }

  test('SPEC §14.4: forty pictures are downloaded four at a time', () async {
    final site = _SlowSite();
    final blobs = BlobStore(db, dir.path, useVips: false, slowDownload: const Duration(minutes: 1));
    final all = [for (var i = 0; i < 40; i++) blobs.fetchRemoteImage(site.fetcher, site.url(i))];
    await _until(() => site.requests == 4);
    await _settle();
    expect(site.requests, 4);

    site.answer(0);
    await all[0];
    await _until(() => site.requests == 5);
    await _settle();
    expect(site.requests, 5, reason: 'one done, one more started');

    for (var i = 1; i < 40; i++) {
      await _until(() => site.asked.containsKey('/$i'));
      site.answer(i);
    }
    expect({for (final b in await Future.wait(all)) b!.sha}, hasLength(40));
  });

  test('SPEC §14.4: one address asked for twice is one download', () async {
    final site = _SlowSite();
    final blobs = BlobStore(db, dir.path, useVips: false);
    final both = [for (var i = 0; i < 2; i++) blobs.fetchRemoteImage(site.fetcher, site.url(1))];
    await _until(() => site.requests == 1);
    site.answer(1);
    final [a, b] = await Future.wait(both);
    expect(a!.sha, b!.sha);
    await blobs.fetchRemoteImage(site.fetcher, site.url(1));
    expect(site.requests, 1);
  });

  test('a picture that failed gives up its place, and is fetched again when asked for', () async {
    final site = _SlowSite();
    final blobs = BlobStore(db, dir.path, useVips: false, slowDownload: const Duration(minutes: 1));
    for (var round = 0; round < 2; round++) {
      final failing = [for (var i = 0; i < 4; i++) expectLater(blobs.fetchRemoteImage(site.fetcher, site.url(i)), throwsA(isA<ProviderException>()))];
      await _until(() => site.requests == (round + 1) * 4);
      for (var i = 0; i < 4; i++) {
        site.answer(i, status: 404);
      }
      await Future.wait(failing);
    }
  });

  test('HUB-5: a site that doesn’t answer keeps its download slot until it ends', () async {
    final site = _SlowSite();
    final blobs = BlobStore(db, dir.path, useVips: false, slowDownload: const Duration(milliseconds: 50));
    final stuck = [for (var i = 0; i < 4; i++) blobs.fetchRemoteImage(site.fetcher, site.url(i))];
    final next = blobs.fetchRemoteImage(site.fetcher, site.url(4));
    await _until(() => site.requests == 4);
    await _settle();
    expect(site.requests, 4, reason: 'patience no longer releases a slot early');
    expect(site.asked.containsKey('/4'), isFalse);
    site.answer(0);
    await _until(() => site.asked.containsKey('/4'));
    site.answer(4);
    expect(await next, isNotNull);
    for (var i = 1; i < 4; i++) {
      site.answer(i);
    }
    expect(await Future.wait(stuck), everyElement(isNotNull), reason: 'a slow one still arrives');
  });

  test('SPEC §14.4: vips runs four at a time, and is looked for once', () async {
    final vips = _SlowVips();
    var running = 0;
    var most = 0;
    var probes = 0;
    final blobs = BlobStore(db, dir.path, run: (tool, args) async {
      if (args.first == '--version') probes++;
      most = ++running > most ? running : most;
      try {
        return await vips.run(tool, args);
      } finally {
        running--;
      }
    });
    final shas = [for (final b in await Future.wait([for (var i = 0; i < 12; i++) blobs.put([i], mime: 'image/jpeg')])) b.sha];
    final made = [for (final sha in shas) blobs.variant(sha, width: 64, height: 64)];
    await _until(() => vips.made == 4);
    await _settle();
    expect(vips.made, 4);
    vips.finish.complete();
    await Future.wait(made);
    expect((vips.made, most, probes), (12, 4, 1));
  });

  test('a picture’s size takes one look at its header', () async {
    final looks = <List<String>>[];
    final blobs = BlobStore(db, dir.path, run: (tool, args) async {
      if (tool != 'vipsheader') return ProcessResult(0, 0, '', '');
      looks.add(args);
      return ProcessResult(0, 0, '${args.last}: 1920x1080 uchar, 3 bands, srgb, jpegload\nwidth: 1920\nheight: 1080\nbands: 3\n', '');
    });
    final entry = await blobs.put([1, 2, 3], mime: 'image/jpeg');
    expect((entry.width, entry.height), (1920, 1080));
    expect(looks, hasLength(1));
  });

  group('SPEC §14.4: the clean-up', () {
    late DateTime now;
    late BlobStore blobs;

    /// Every address answers with the picture its path names, whatever the site.
    var requests = 0;
    final fetcher = Fetcher(
      client: MockClient((req) async {
        requests++;
        return http.Response.bytes([0xFF, 0xD8, int.parse(req.url.pathSegments.last)], 200, headers: {'content-type': 'image/jpeg'});
      }),
      maxRetries: 0,
    );
    Future<BlobEntry> fetch(String url) async => (await blobs.fetchRemoteImage(fetcher, Uri.parse(url)))!;
    void later(int days) => now = now.add(Duration(days: days));
    bool kept(BlobEntry b) => blobs.fileFor(b.sha).existsSync();

    setUp(() {
      now = DateTime.utc(2026, 12, 2);
      requests = 0;
      blobs = BlobStore(db, dir.path, useVips: false, clock: () => now);
    });

    test('a picture from the web goes 90 days after it was last opened, with its variants', () async {
      final shown = await fetch('https://food.example/1');
      final forgotten = await fetch('https://food.example/2');
      final pointedAt = await fetch('https://food.example/3');
      for (final b in [shown, forgotten]) {
        File(p.join(dir.path, 'v', '${b.sha}_64x64_c.jpg')).writeAsStringSync('small');
      }
      later(89);
      expect(await blobs.garbageCollect({pointedAt.sha}), 0);
      await fetch('https://food.example/1');
      later(1);
      expect(await blobs.garbageCollect({pointedAt.sha}), 1);
      expect([kept(shown), kept(forgotten), kept(pointedAt)], [true, false, true]);
      expect(variants(), ['${shown.sha}_64x64_c.jpg']);
      expect(await blobs.entry(forgotten.sha), isNull);
      expect({for (final o in await db.select(db.blobOrigins).get()) o.sha}, {shown.sha, pointedAt.sha});

      expect(requests, 3);
      expect(kept(await fetch('https://food.example/2')), isTrue, reason: 'asked for again, it is downloaded again');
      expect(requests, 4);
    });

    test('an upload goes after 7 days, one opened by its sha since stays', () async {
      final left = await blobs.put([1], mime: 'image/jpeg');
      final opened = await blobs.put([2], mime: 'image/jpeg');
      final again = await blobs.put([3], mime: 'image/jpeg');
      later(6);
      expect(await blobs.garbageCollect({}), 0);
      await blobs.opened(opened);
      await blobs.put([3], mime: 'image/jpeg');
      later(1);
      expect(await blobs.garbageCollect({}), 1);
      expect([kept(left), kept(opened), kept(again)], [false, true, true]);
    });

    test('more than one delete takes at once all go', () async {
      for (var i = 0; i < 450; i++) {
        await blobs.put([i ~/ 256, i % 256], mime: 'image/jpeg');
      }
      later(8);
      expect(await blobs.garbageCollect({}), 450);
      expect(await db.select(db.blobs).get(), isEmpty);
    });

    test('looking often writes once a day', () async {
      final b = await fetch('https://food.example/1');
      now = now.add(const Duration(hours: 23));
      await fetch('https://food.example/1');
      expect((await blobs.entry(b.sha))!.lastReadMs, isNull);
      now = now.add(const Duration(hours: 1));
      await fetch('https://food.example/1');
      expect((await blobs.entry(b.sha))!.lastReadMs, now.millisecondsSinceEpoch);
    });
  });

  test('SPEC §14.4: one picture at two addresses is downloaded once from each', () async {
    final site = _SlowSite();
    final blobs = BlobStore(db, dir.path, useVips: false);
    // At once, then one after the other: the same bytes from every address.
    final urls = [for (final host in ['a', 'b', 'c']) Uri.parse('https://$host.example/$host')];
    http.Response picture() => http.Response.bytes([0xFF, 0xD8, 7], 200, headers: {'content-type': 'image/jpeg'});
    final both = [for (final u in urls.take(2)) blobs.fetchRemoteImage(site.fetcher, u)];
    await _until(() => site.requests == 2);
    site.asked['/a']!.complete(picture());
    site.asked['/b']!.complete(picture());
    final [a, b] = await Future.wait(both);
    final third = blobs.fetchRemoteImage(site.fetcher, urls[2]);
    await _until(() => site.requests == 3);
    site.asked['/c']!.complete(picture());
    expect({a!.sha, b!.sha, (await third)!.sha}, hasLength(1));

    for (final u in urls) {
      expect((await blobs.fetchRemoteImage(site.fetcher, u))!.sha, a.sha);
    }
    expect(site.requests, 3);
  });

  test('a picture whose file went missing is written again', () async {
    final blobs = BlobStore(db, dir.path, useVips: false);
    final b = await blobs.put([1, 2, 3], mime: 'image/jpeg');
    blobs.fileFor(b.sha).deleteSync();
    await blobs.put([1, 2, 3], mime: 'image/jpeg');
    expect(await blobs.fileFor(b.sha).readAsBytes(), [1, 2, 3]);
  });

  test('what rows point at: live photos, and recipes and tiles by their web address', () async {
    final blobs = BlobStore(db, dir.path, useVips: false);
    Future<String> stored(int i, [String? origin]) async => (await blobs.put([i], mime: 'image/jpeg', origin: origin)).sha;
    final photo = await stored(1);
    final removed = await stored(2);
    final recipe = await stored(3, 'https://food.example/a%20b.jpg');
    await stored(3, 'https://food.example/other.jpg');
    final deletedRecipe = await stored(4, 'https://food.example/gone.jpg');
    final catalog = await stored(5, catalogPhotoUrl('chicken-tacos'));
    final tile = await stored(6, 'https://music.example/art.jpg');
    final search = await stored(7, 'https://food.example/search.jpg');
    final drawing = await stored(8);

    await db.into(db.photoItems).insert(PhotoItemsCompanion.insert(id: 'p1', blobRef: Value(photo)));
    await db.into(db.photoItems).insert(PhotoItemsCompanion.insert(id: 'p2', blobRef: Value(removed), deleted: const Value(true)));
    await db.into(db.recipes).insert(RecipesCompanion.insert(id: 'r1', imageUrl: const Value('https://Food.example/a b.jpg')));
    await db.into(db.recipes).insert(RecipesCompanion.insert(id: 'r2', imageUrl: const Value('https://food.example/gone.jpg'), deleted: const Value(true)));
    await db.into(db.recipes).insert(RecipesCompanion.insert(id: 'r3', source: const Value('catalog'), sourceId: const Value('chicken-tacos')));
    await db.into(db.musicTiles).insert(MusicTilesCompanion.insert(id: 'm1', artUrl: const Value('https://music.example/art.jpg')));
    await db.into(db.notes).insert(NotesCompanion.insert(id: 'n1', blobRef: Value(drawing), deleted: const Value(true)));

    final kept = await referencedBlobs(db);
    expect(kept, {photo, recipe, catalog, tile, drawing}, reason: 'a deleted note can come back, a removed photo is still at its source');
    expect(kept.intersection({removed, deletedRecipe, search}), isEmpty);
  });
}
