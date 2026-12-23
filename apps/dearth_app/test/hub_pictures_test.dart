import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dearth_app/core/pictures/hub_pictures.dart';
import 'package:dearth_app/core/pictures/picture_store.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The Hub's pictures on this device's disk (SPEC §8.4.7, §12.1) and the size
/// they are decoded at (§12.5). Real files, and for one test a real Hub, so
/// these are plain tests.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The binding answers every request with a 400.
  HttpOverrides.global = null;

  late Directory tmp;
  setUp(() async => tmp = await Directory.systemTemp.createTemp('dearth-pictures-'));
  tearDown(() async {
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    await tmp.delete(recursive: true);
  });

  PictureStore storeAt({Map<PictureShelf, int> cap = const {}}) => PictureStore(() async => '${tmp.path}/pictures', capBytes: cap);
  String sha(String c) => c * 64;
  Uint8List bytes(int n) => Uint8List(n)..fillRange(0, n, 7);
  File file(PictureShelf shelf, String name) => File('${tmp.path}/pictures/${shelf.name}/$name');

  Future<Uint8List> png(int w, int h) async {
    final rec = ui.PictureRecorder();
    ui.Canvas(rec).drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), ui.Paint()..color = const ui.Color(0xFF3366AA));
    final picture = rec.endRecording();
    final image = await picture.toImage(w, h);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    return data!.buffer.asUint8List();
  }

  /// The decoded size of [image], or the error it ended in.
  Future<(int, int)> sizeOf(ImageProvider image) {
    final done = Completer<(int, int)>();
    final stream = image.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        if (!done.isCompleted) done.complete((info.image.width, info.image.height));
        info.dispose();
        stream.removeListener(listener);
      },
      onError: (e, _) {
        if (!done.isCompleted) done.completeError(e);
      },
    );
    stream.addListener(listener);
    // Outside a widget test nothing pumps the frame the image arrives in.
    final frames = Timer.periodic(const Duration(milliseconds: 10), (_) {
      SchedulerBinding.instance
        ..handleBeginFrame(null)
        ..handleDrawFrame();
    });
    return done.future.timeout(const Duration(seconds: 20)).whenComplete(frames.cancel);
  }

  group('PictureStore', () {
    test('§8.4.7: what is kept is there after a restart; a half-written file isn’t', () async {
      final a = storeAt();
      expect(await a.add(PictureShelf.photos, 'x_1x1_fit', bytes(10)), isTrue);
      file(PictureShelf.photos, 'y_1x1_fit.part').writeAsBytesSync(bytes(4));
      file(PictureShelf.photos, 'z_1x1_fit').writeAsBytesSync(const []);

      final b = storeAt();
      expect(b.has(PictureShelf.photos, 'x_1x1_fit'), isFalse, reason: 'not read yet');
      await b.open();
      expect(b.has(PictureShelf.photos, 'x_1x1_fit'), isTrue);
      expect(b.has(PictureShelf.photos, 'z_1x1_fit'), isFalse, reason: 'a power cut left it empty');
      expect([for (final f in Directory('${tmp.path}/pictures/photos').listSync()) f.uri.pathSegments.last], ['x_1x1_fit']);
    });

    test('§12.1: a full shelf drops the longest unused, and only its own', () async {
      final s = storeAt(cap: {PictureShelf.photos: 250});
      await s.add(PictureShelf.recipes, 'r_1x1_fit', bytes(200));
      await s.add(PictureShelf.photos, 'a_1x1_fit', bytes(100));
      await s.add(PictureShelf.photos, 'b_1x1_fit', bytes(100));
      s.use(PictureShelf.photos, 'a_1x1_fit');
      await s.add(PictureShelf.photos, 'c_1x1_fit', bytes(100));
      expect([for (final n in 'abc'.split('')) s.has(PictureShelf.photos, '${n}_1x1_fit')], [true, false, true]);
      expect(file(PictureShelf.photos, 'b_1x1_fit').existsSync(), isFalse);
      expect(s.has(PictureShelf.recipes, 'r_1x1_fit'), isTrue);
    });

    test('§12.1: the order survives a restart', () async {
      final s = storeAt();
      for (final n in ['a', 'b', 'c']) {
        await s.add(PictureShelf.photos, '${n}_1x1_fit', bytes(100));
      }
      final now = DateTime.now();
      file(PictureShelf.photos, 'a_1x1_fit').setLastModifiedSync(now.subtract(const Duration(days: 1)));
      file(PictureShelf.photos, 'b_1x1_fit').setLastModifiedSync(now.subtract(const Duration(days: 3)));
      file(PictureShelf.photos, 'c_1x1_fit').setLastModifiedSync(now.subtract(const Duration(days: 2)));
      final again = storeAt(cap: {PictureShelf.photos: 300});
      await again.add(PictureShelf.photos, 'd_1x1_fit', bytes(100));
      expect([for (final n in 'abcd'.split('')) again.has(PictureShelf.photos, '${n}_1x1_fit')], [true, false, true, true]);
    });

    test('leaving the household deletes its pictures; the store goes on working', () async {
      final s = storeAt();
      await s.add(PictureShelf.photos, 'a_1x1_fit', bytes(10));
      await s.clear();
      expect(s.has(PictureShelf.photos, 'a_1x1_fit'), isFalse);
      expect(file(PictureShelf.photos, 'a_1x1_fit').existsSync(), isFalse);
      expect(await s.add(PictureShelf.photos, 'b_1x1_fit', bytes(10)), isTrue);
    });

    test('a folder that can’t be used keeps nothing and breaks nothing', () async {
      final s = PictureStore(() async => throw const FileSystemException('no storage'));
      expect(await s.add(PictureShelf.photos, 'a_1x1_fit', bytes(10)), isFalse);
      expect(s.use(PictureShelf.photos, 'a_1x1_fit'), isNull);
      await s.clear();
    });
  });

  group('HubPicture.decodeSize (PERF-2)', () {
    ui.TargetImageSize at(HubPicture p, int w, int h) => p.decodeSize(w, h);
    test('§12.5: an original is decoded as large as it is shown, never enlarged', () {
      final filling = HubPicture.blob(sha('a'), width: 1920, height: 1080, fill: true);
      expect((at(filling, 4000, 3000).width, at(filling, 4000, 3000).height), (1920, 1440), reason: 'covers the screen');
      expect(at(filling, 1440, 1080).width, isNull, reason: 'the Hub sized it already');
      final whole = HubPicture.blob(sha('a'), width: 1920, height: 1080);
      expect((at(whole, 3000, 4000).width, at(whole, 3000, 4000).height), (810, 1080), reason: 'fits inside it');
      final wide = HubPicture.blob(sha('a'), width: 600);
      expect((at(wide, 4000, 3000).width, at(wide, 4000, 3000).height), (600, 450));
      expect(at(HubPicture.backdrop(sha('a')), 4000, 3000).width, 96, reason: 'an original stretched from 96 px blurs like the Hub’s copy');
    });
  });

  group('HubPictures', () {
    test('FR-SSV-06: photos kept on this display outlive the Hub, a restart and a new pairing', () async {
      final hub = await DearthHub.start(
        HubConfig(dataDir: '${tmp.path}/hub', secretKey: 's' * 32, port: 0, host: '127.0.0.1', autoApprove: true, jobsEnabled: false, fakeProviders: true),
        inMemory: true,
      );
      var stopped = false;
      addTearDown(() async => stopped ? null : await hub.stop());
      Future<HubApi> pair() async {
        final api = HubApi(hub.url);
        final ticket = await api.startPairing(name: 'Frame', platform: 'test');
        api.token = (await api.pairingStatus(ticket)).token;
        return api;
      }

      final api = await pair();
      final kept = (await api.uploadBlob(await png(400, 300), 'image/png'))['sha']! as String;
      final never = (await api.uploadBlob(await png(300, 300), 'image/png'))['sha']! as String;
      final slide = HubPicture.blob(kept, width: 1920, height: 1080, fill: true);
      expect(await HubPictures(api, storeAt()).keep(slide), Kept.yes);
      expect(await HubPictures(api, storeAt()).keep(HubPicture.blob(sha('0'), width: 10)), Kept.missing);

      final paired = await pair();
      expect(paired.token, isNot(api.token));
      await hub.stop();
      stopped = true;

      final after = HubPictures(paired, storeAt());
      expect(await after.keep(slide), Kept.yes, reason: 'the token is no part of the name');
      expect(await after.keep(HubPicture.blob(never, width: 1920, height: 1080)), Kept.away);
      expect(after.keptPhotos(edge: 1920), {kept});
      expect(await sizeOf(after.image(slide)), (400, 300));
      expect(await sizeOf(after.image(HubPicture.blob(kept, width: 960, height: 1080, crop: true))), (400, 300), reason: 'another size of it stands in');
      await expectLater(sizeOf(after.image(HubPicture.blob(never, width: 1920, height: 1080))), throwsA(isA<HubApiException>()));
    });

    test('a picture is fetched once, whoever asks, and read from the disk after', () async {
      final photo = await png(40, 30);
      var asked = 0;
      final api = HubApi(Uri.parse('http://hub.test'), token: 'secret', client: MockClient((req) async {
        asked++;
        return http.Response.bytes(photo, 200, headers: {'content-type': 'image/png'});
      }));
      final pictures = HubPictures(api, storeAt());
      final p = HubPicture.blob(sha('a'), width: 100, height: 100);
      final shown = sizeOf(pictures.image(p));
      expect(await Future.wait([pictures.keep(p), pictures.keep(p)]), [Kept.yes, Kept.yes]);
      expect(await shown, (40, 30));
      expect(await sizeOf(pictures.image(HubPicture.blob(sha('a'), width: 100, height: 100, fill: true))), (40, 30));
      expect(asked, 1);
      final names = [for (final f in Directory('${tmp.path}/pictures').listSync(recursive: true).whereType<File>()) f.path];
      expect(names.single, isNot(contains('secret')));
    });

    test('a JPEG cut short is never kept', () async {
      final api = HubApi(Uri.parse('http://hub.test'), client: MockClient((_) async => http.Response.bytes([0xFF, 0xD8, 1, 2, 3, 4], 200, headers: {'content-type': 'image/jpeg'})));
      final pictures = HubPictures(api, storeAt());
      final p = HubPicture.blob(sha('a'), width: 100);
      expect(await pictures.keep(p), Kept.unsaved);
      expect(pictures.has(p), isFalse);
    });

    test('a file that can’t be read is dropped and fetched again', () async {
      final photo = await png(40, 30);
      final api = HubApi(Uri.parse('http://hub.test'), client: MockClient((_) async => http.Response.bytes(photo, 200, headers: {'content-type': 'image/png'})));
      final store = storeAt();
      final p = HubPicture.blob(sha('a'), width: 100);
      await store.add(p.shelf, p.name, bytes(50));
      expect(await sizeOf(HubPictures(api, store).image(p)), (40, 30));
    });

    test('§7.2 (PERF-2): with nothing kept (the Hub built in) an original is still decoded at its size on screen', () async {
      final photo = await png(1200, 900);
      final api = HubApi(Uri.parse('http://127.0.0.1:1'), client: MockClient((_) async => http.Response.bytes(photo, 200, headers: {'content-type': 'image/png'})));
      final pictures = HubPictures(api, null);
      expect(pictures.keeps, isFalse);
      expect(await sizeOf(pictures.image(HubPicture.blob(sha('a'), width: 400, height: 200, fill: true))), (400, 300));
      expect(Directory('${tmp.path}/pictures').existsSync(), isFalse);
    });
  });
}
