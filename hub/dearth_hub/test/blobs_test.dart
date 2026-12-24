import 'dart:async';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show Fetcher, ProviderException;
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

  test('SPEC §14.4: a site that doesn’t answer doesn’t hold up the others', () async {
    final site = _SlowSite();
    final blobs = BlobStore(db, dir.path, useVips: false, slowDownload: const Duration(milliseconds: 50));
    final stuck = [for (var i = 0; i < 4; i++) blobs.fetchRemoteImage(site.fetcher, site.url(i))];
    final next = blobs.fetchRemoteImage(site.fetcher, site.url(4));
    await _until(() => site.asked.containsKey('/4'));
    site.answer(4);
    expect(await next, isNotNull);

    for (var i = 0; i < 4; i++) {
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
}
