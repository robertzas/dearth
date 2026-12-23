import 'dart:async';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/native.dart';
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
}
