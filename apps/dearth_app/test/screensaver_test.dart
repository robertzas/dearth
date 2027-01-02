import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dearth_app/app/app.dart';
import 'package:dearth_app/app/display_state.dart';
import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/env.dart';
import 'package:dearth_app/core/pictures/hub_pictures.dart';
import 'package:dearth_app/core/pictures/picture_store.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/sound.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/features/photos/art_pack.dart';
import 'package:dearth_app/features/photos/photos_data.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart' show DColors, DThemeMode;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart' show Color, FadeTransition, Image, Opacity, PaintingBinding, RawImage, Size, SizedBox, Text, Transform;

import 'support/app_harness.dart';

/// The photo frame and the night clock (SPEC §10.4 FR-SSV, §10.12 FR-DSP).
/// They render above the app's Navigator, so these also guard the layer's
/// Material (text style) and its own Navigator (sheets).
void main() {
  const sha = 'a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f9';

  Future<void> addPhoto(AppHarness h) => h.write((w) => [
        w.op('photo_sources', 'src-nas', {'kind': 'folder', 'name': 'Family NAS', 'enabled': true}),
        w.op('photo_items', 'ph-lake', {
          'source_id': 'src-nas',
          'blob_ref': sha,
          'taken_ms': DateTime.utc(2024, 7, 14, 18).millisecondsSinceEpoch,
          'width': 1600,
          'height': 1000,
          'location': 'Lake Dillon',
        }),
      ]);

  test('FR-PHO-01: one image in two sources shows once, the first copy kept', () {
    PhotoItem item(String id, String source, String? blob) =>
        PhotoItem(id: id, syncClock: '{}', syncHlc: '', syncSeq: 0, deleted: false, sourceId: source, blobRef: blob, hidden: false, favorite: false);
    final photos = uniquePhotos([item('a1', 'album', 'x'), item('b1', 'copy', 'x'), item('a2', 'album', 'y'), item('n', 'album', null)]);
    expect(photos.map((p) => p.id), ['a1', 'a2', 'n']);
  });

  testWidgets('PERF-8: the display layer switches to and from the photo frame with no full-screen fade layer', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    final display = h.container.read(displayProvider.notifier);
    display.startScreensaver();
    // The frame the old AnimatedSwitcher began its 600 ms fade on.
    await tester.pump();
    expect(byId('screensaver'), findsOneWidget);
    expect(find.ancestor(of: byId('screensaver'), matching: find.byType(FadeTransition)), findsNothing, reason: 'no opacity layer over the full-screen frame');
    expect(find.ancestor(of: byId('screensaver'), matching: find.byType(Opacity)), findsNothing);

    display.wake();
    await tester.pump();
    expect(byId('screensaver'), findsNothing, reason: 'waking drops the frame at once, not over a 600 ms fade');
    expect(byId('screen.home'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-SSV-05: overlays and the night clock use themed text, never the fallback style', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    final display = h.container.read(displayProvider.notifier);
    display.startScreensaver();
    await h.settle();
    expect(byId('screensaver'), findsOneWidget);
    expect(byId('ss.clock'), findsOneWidget);
    expectNoFallbackText(byId('screensaver'));

    display.state = display.state.copyWith(mode: DisplayMode.night);
    await h.settle();
    expect(byId('nightclock'), findsOneWidget);
    expectNoFallbackText(byId('nightclock'));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-DSP-04: the night clock follows high-contrast/color-blind settings and its text meets AA', (tester) async {
    double contrast(Color a, Color b) {
      final la = a.computeLuminance(), lb = b.computeLuminance();
      return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
    }

    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    final time = h.container.read(householdTimeProvider);
    final tomorrow = h.container.read(todayProvider).addDays(1);
    await h.write((w) => [
          w.op('events', 'ev-night', {
            'source_id': Ids.familyCalendar,
            'title': 'Early swim',
            'start_ms': time.msAt(tomorrow, 9),
            'end_ms': time.msAt(tomorrow, 10),
            'tz': time.zoneName,
            'profile_ids': const <String>[],
          }),
        ]);
    final display = h.container.read(displayProvider.notifier);
    display.startScreensaver();
    await h.settle();
    display.state = display.state.copyWith(mode: DisplayMode.night);
    await h.settle();

    Text textOf(String text) => tester.widget<Text>(find.descendant(of: byId('nightclock'), matching: find.textContaining(text)).first);
    const normal = DColors.night;
    final normalTomorrow = textOf('Tomorrow');
    expect(normalTomorrow.style?.color, normal.inkPrimary);
    expect(contrast(normalTomorrow.style!.color!, normal.surface), greaterThanOrEqualTo(4.5));

    await h.write((w) => [
          w.op('devices', Session.demoDeviceId, {
            'settings': const DeviceSettings(highContrast: true, colorBlind: true).settingsJson(),
          }),
        ]);
    await h.settle();
    final hc = DColors.of(DThemeMode.night, highContrast: true, colorBlind: true);
    final texts = find.descendant(of: byId('nightclock'), matching: find.byType(Text));
    final styled = [for (final e in texts.evaluate()) e.widget as Text];
    expect(styled.any((t) => t.style?.color == hc.inkPrimary), isTrue, reason: 'high-contrast ink is applied');
    expect(styled.any((t) => t.style?.color == hc.inkSecondary), isTrue, reason: 'high-contrast secondary ink is applied');
    expect(styled.any((t) => t.style?.color == normal.inkSecondary), isFalse, reason: 'the dim default palette is replaced');
    expect(textOf('Tomorrow').style?.color, hc.inkPrimary);
    expect(contrast(textOf('Tomorrow').style!.color!, hc.surface), greaterThanOrEqualTo(4.5));
    expect(contrast(hc.inkSecondary, hc.surface), greaterThanOrEqualTo(4.5));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-PHO-09: a long press opens the photo’s source and date over the frame; hide skips it', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await addPhoto(h);
    h.container.read(displayProvider.notifier).startScreensaver();
    await h.settle();

    await tester.longPress(byId('screensaver'));
    await h.settle();
    expect(byId('ss.options'), findsOneWidget, reason: 'no PINs in the demo, so the options open at once');
    final about = find.descendant(of: byId('ss.about'), matching: find.byType(Text));
    expect(tester.widget<Text>(about).data, 'July 2024 · Lake Dillon\nFrom Family NAS');
    expectNoFallbackText(byId('screensaver'));

    await tester.tap(byId('ss.hide'));
    await h.settle();
    final row = await tester.runAsync(() => (h.db.select(h.db.photoItems)..where((p) => p.id.equals('ph-lake'))).getSingle());
    expect(row!.hidden, isTrue);
    expect(byId('ss.options'), findsNothing);
    expect(byId('screensaver'), findsOneWidget, reason: 'choosing an option doesn’t wake the display');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-PHO-09: with a PIN set, the grown-up PIN pad opens over the frame first', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await addPhoto(h);
    final adult = await tester.runAsync(() => (h.db.select(h.db.profiles)..where((p) => p.role.equals(ProfileRole.adult))).get());
    await h.write((w) => [w.op('profiles', adult!.first.id, {'pin_hash': hashPin('2468', iterations: 1000)})]);
    h.container.read(displayProvider.notifier).startScreensaver();
    await h.settle();

    await tester.longPress(byId('screensaver'));
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);
    expect(byId('ss.options'), findsNothing);
    await h.shutdown();
    handle.dispose();
  });

  group('the deck', () {
    PhotoItem item(String id, {bool portrait = false}) => PhotoItem(
          id: id, syncClock: '{}', syncHlc: '', syncSeq: 0, deleted: false, sourceId: 'album', blobRef: id, hidden: false, favorite: false, //
          width: portrait ? 900 : 1600, height: portrait ? 1600 : 900,
        );
    List<String> ids(Iterable<Slide> slides) => [for (final s in slides) ...s.photos.map((p) => p.id)];

    test('FR-SSV-06: it tells which photos come next, and those come', () {
      final pool = [for (var i = 0; i < 30; i++) item('p$i', portrait: i.isEven)];
      final deck = SlideDeck(random: math.Random(1));
      final ahead = ids(deck.ahead(pool, landscape: true, photos: 20));
      expect(ahead.length, inInclusiveRange(20, 21), reason: 'a pair can end it');
      final shown = <String>[];
      while (shown.length < ahead.length) {
        shown.addAll(ids([deck.next(pool, landscape: true, artCount: 1)]));
      }
      expect(shown, ahead);
      while (shown.length < 30) {
        shown.addAll(ids([deck.next(pool, landscape: true, artCount: 1)]));
      }
      expect(shown.toSet(), hasLength(30), reason: 'FR-SSV-02: no repeats until every photo was shown');
      expect(deck.ahead(pool.take(3).toList(), landscape: true, photos: 200).expand((s) => s.photos), hasLength(3));
    });

    test('FR-PHO-09: a photo hidden after it was dealt never shows, and a new one joins this shuffle', () {
      final pool = [for (var i = 0; i < 20; i++) item('p$i')];
      final deck = SlideDeck(random: math.Random(2));
      final gone = ids(deck.ahead(pool, landscape: true, photos: 10))[3];
      final now = [...pool.where((p) => p.id != gone), item('new')];
      final shown = [for (var i = 0; i < 20; i++) ...ids([deck.next(now, landscape: true, artCount: 1)])];
      expect(shown, isNot(contains(gone)));
      expect(shown.toSet(), {for (final p in now) p.id});
    });

    test('FR-SSV-04: turning the screen deals the pairs again', () {
      final pool = [for (var i = 0; i < 6; i++) item('p$i', portrait: true)];
      final deck = SlideDeck(random: math.Random(3));
      expect(deck.ahead(pool, landscape: true, photos: 6), hasLength(3));
      final alone = deck.ahead(pool, landscape: false, photos: 6);
      expect(alone, hasLength(6));
      expect(ids(alone).toSet(), hasLength(6));
    });
  });

  group('with a Hub', () {
    late Directory tmp;
    late Uint8List photo;
    late bool up;
    final asked = <Uri>[];
    String shaOf(int i) => '$i' * 64;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('dearth-frame-');
      up = true;
      asked.clear();
    });
    tearDown(() => tmp.deleteSync(recursive: true));
    Directory folder() => Directory('${tmp.path}/pictures');

    Future<AppHarness> frame(WidgetTester tester, {required bool keeps, required (int, int) size, List<Override> extra = const []}) async {
      photo = (await tester.runAsync(() => _png(size.$1, size.$2)))!;
      final api = HubApi(Uri.parse('http://hub.test'), token: 't', client: MockClient((req) async {
        if (!up) throw http.ClientException('Connection refused');
        if (!req.url.path.startsWith('/api/blobs/')) return http.Response('{}', 404);
        asked.add(req.url);
        return http.Response.bytes(photo, 200, headers: {'content-type': 'image/png'});
      }));
      addTearDown(() => PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages());
      return AppHarness.demo(tester, overrides: [
        hubApiProvider.overrideWithValue(api),
        pictureStoreProvider.overrideWithValue(keeps ? PictureStore(() async => folder().path) : null),
        ...extra,
      ]);
    }

    Future<void> addPhotos(AppHarness h, Iterable<int> which) => h.write((w) => [
          w.op('photo_sources', 'src-nas', {'kind': 'folder', 'name': 'Family NAS', 'enabled': true}),
          for (final i in which) w.op('photo_items', 'ph-$i', {'source_id': 'src-nas', 'blob_ref': shaOf(i), 'width': 1600, 'height': 1000}),
        ]);

    /// The decoded sizes of the pictures on the frame.
    List<(int, int)> showing(WidgetTester tester) => [
          for (final r in tester.widgetList<RawImage>(find.descendant(of: find.descendant(of: byId('screensaver'), matching: find.byType(Image)), matching: find.byType(RawImage))))
            if (r.image case final image?) (image.width, image.height),
        ];

    Future<void> until(AppHarness h, bool Function() done, {required String what}) async {
      for (var i = 0; i < 60 && !done(); i++) {
        await h.settle(5);
        if (!done()) await h.tester.pump(const Duration(milliseconds: 500));
      }
      expect(done(), isTrue, reason: what);
    }

    testWidgets('FR-SSV-06 (PERF-1): the frame keeps the photos coming up, and shows them with the Hub stopped', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await frame(tester, keeps: true, size: (320, 200));
      await addPhotos(h, [1, 2, 3, 4]);
      final display = h.container.read(displayProvider.notifier);
      display.startScreensaver();
      Set<String> kept() => {for (final f in Directory('${folder().path}/photos').listSync()) if (!f.path.endsWith('.part')) f.uri.pathSegments.last.substring(0, 64)};
      await until(h, () => Directory('${folder().path}/photos').existsSync() && kept().length == 4, what: 'every photo coming up is on the disk');
      expect(asked, hasLength(4), reason: 'each was fetched once');

      // The Hub stops, and the app starts again: nothing in memory, a new
      // shuffle, and photos it has never fetched.
      up = false;
      display.wake();
      await h.settle();
      h.container
        ..invalidate(slideDecksProvider)
        ..invalidate(hubPicturesProvider);
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      await addPhotos(h, [5, 6, 7, 8]);
      display.startScreensaver();
      await until(h, () => showing(tester).isNotEmpty, what: 'a photo shows');
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(seconds: 30));
        await h.settle(30);
        expect(find.byType(ArtScene), findsNothing, reason: 'slide $i');
        expect(showing(tester), isNotEmpty, reason: 'slide $i');
      }
      expect(asked, hasLength(4));

      // It is back: the photos it couldn't have come after all.
      up = true;
      h.container.invalidate(hubPicturesProvider);
      await until(h, () => kept().length == 8, what: 'the rest is kept');
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('FR-SSV-06: with nothing kept and the Hub gone, the art pack shows', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await frame(tester, keeps: true, size: (320, 200));
      up = false;
      await addPhotos(h, [1, 2]);
      h.container.read(displayProvider.notifier).startScreensaver();
      await until(h, () => find.byType(ArtScene).evaluate().isNotEmpty, what: 'art shows');
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('§12.5 (PERF-2): in Solo mode a full-size photo is decoded at the size of the screen', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await frame(tester, keeps: false, size: (3000, 2250));
      await addPhotos(h, [1]);
      h.container.read(displayProvider.notifier).startScreensaver();
      await until(h, () => showing(tester).isNotEmpty, what: 'the photo shows');
      expect(showing(tester).toSet(), {(1920, 1440)});
      await tester.pump(const Duration(seconds: 26));
      await h.settle();
      await tester.pump(const Duration(seconds: 6));
      await h.settle();
      expect(asked, hasLength(1), reason: 'the precache and the slide share one image');
      expect(tmp.listSync(), isEmpty);
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('FR-SSV: flipping Ken Burns on and off while a photo slide is mounted animates without crashing', (tester) async {
      final handle = tester.ensureSemantics();
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      photo = (await tester.runAsync(() => _png(320, 200)))!;
      final api = HubApi(Uri.parse('http://hub.test'), token: 't', client: MockClient((req) async {
        if (!req.url.path.startsWith('/api/blobs/')) return http.Response('{}', 404);
        return http.Response.bytes(photo, 200, headers: {'content-type': 'image/png'});
      }));
      addTearDown(() {
        api.close();
        PaintingBinding.instance.imageCache
          ..clear()
          ..clearLiveImages();
      });
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = DearthDb(NativeDatabase.memory());
      final container = ProviderContainer(overrides: [
        // A normal display (not the E2E reduced-motion profile): Ken Burns is
        // enabled only when reduced motion is off.
        envProvider.overrideWithValue(AppEnv(fakeNow: AppHarness.defaultNow)),
        dbProvider.overrideWithValue(db),
        sessionStoreProvider.overrideWith((ref) => SessionStore(db, secure: false)),
        nodeIdProvider.overrideWithValue('dtest'),
        actorProvider.overrideWith((ref) => ref.watch(grownUpActorProvider)),
        soundProvider.overrideWithValue(const SilentSound()),
        hubApiProvider.overrideWithValue(api),
        pictureStoreProvider.overrideWithValue(null),
      ]);
      await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const DearthApp()));
      Future<void> settle([int frames = 20]) async {
        for (var i = 0; i < frames; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      final demo = container.read(sessionProvider.notifier).startDemo();
      await settle(30);
      await tester.runAsync(() => demo);
      final w = container.read(writerProvider);
      await tester.runAsync(() => w.commit([settingOp(w, SettingKeys.screensaver, {'kenBurns': false})]));
      await tester.runAsync(() => w.commit([
            w.op('photo_sources', 'src-nas', {'kind': 'folder', 'name': 'Family NAS', 'enabled': true}),
            w.op('photo_items', 'ph-1', {'source_id': 'src-nas', 'blob_ref': shaOf(1), 'width': 1600, 'height': 1000}),
          ]));
      await settle();
      container.read(displayProvider.notifier).startScreensaver();
      for (var i = 0; i < 60 && showing(tester).isEmpty; i++) {
        await settle(5);
        if (showing(tester).isEmpty) await tester.pump(const Duration(milliseconds: 500));
      }
      expect(showing(tester), isNotEmpty, reason: 'the photo shows');
      double maxScale() {
        var max = 1.0;
        for (final t in tester.widgetList<Transform>(find.descendant(of: byId('screensaver'), matching: find.byType(Transform)))) {
          max = math.max(max, t.transform.getMaxScaleOnAxis());
        }
        return max;
      }

      expect(maxScale(), closeTo(1.0, 0.001), reason: 'no pan/zoom yet');
      await tester.runAsync(() => w.commit([settingOp(w, SettingKeys.screensaver, {'kenBurns': true})]));
      await settle(5);
      expect(tester.takeException(), isNull, reason: 'the keyed slide stayed mounted; its controller is created in didUpdateWidget');
      await tester.pump(const Duration(seconds: 2));
      await settle(5);
      expect(maxScale(), greaterThan(1.0), reason: 'the new controller is attached and running');
      expect(byId('screensaver'), findsOneWidget);

      await tester.runAsync(() => w.commit([settingOp(w, SettingKeys.screensaver, {'kenBurns': false})]));
      await settle(5);
      expect(tester.takeException(), isNull);
      expect(maxScale(), closeTo(1.0, 0.001));
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(db.close);
      handle.dispose();
    });
  });
}

Future<Uint8List> _png(int w, int h) async {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), ui.Paint()..color = const ui.Color(0xFF3366AA));
  final picture = rec.endRecording();
  final image = await picture.toImage(w, h);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}
