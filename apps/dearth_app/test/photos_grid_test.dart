import 'dart:convert';

import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/pictures/hub_pictures.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/features/photos/photos_data.dart';
import 'package:dearth_app/features/photos/photos_screen.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

/// SPEC §12.5: the photo grid asks the Hub for thumbnails at the size the grid
/// actually shows each tile, not a fixed 240 dp.
class _RecordingPictures extends HubPictures {
  _RecordingPictures() : super(HubApi(Uri.parse('http://hub.invalid')), null);

  final asked = <HubPicture>[];

  @override
  ImageProvider image(HubPicture picture) {
    asked.add(picture);
    // A valid 1×1 transparent PNG: enough for Image to resolve in a widget test.
    return MemoryImage(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='));
  }
}

void main() {
  test('SPEC §12.5: thumbnail pixels are the shown cell at device pixels, rounded up', () {
    expect(photoThumbPixels(301.2, 2), 603);
    expect(photoThumbPixels(342.4, 3), 1028);
  });

  Future<void> expectRequestedAtCellSize(WidgetTester tester, {required Size logical, required double dpr, required int cols}) async {
    final pictures = _RecordingPictures();
    final items = [
      for (var i = 0; i < cols; i++)
        PhotoItem(
          id: 'ph-$i',
          syncClock: '{}',
          syncHlc: '',
          syncSeq: 0,
          deleted: false,
          sourceId: 'src-nas',
          blobRef: String.fromCharCode(0x61 + i) * 64,
          hidden: false,
          favorite: false,
        ),
    ];
    final h = await AppHarness.demo(tester, overrides: [
      photoItemsProvider.overrideWithValue(AsyncValue<List<PhotoItem>>.data(items)),
      hubPicturesProvider.overrideWithValue(pictures),
    ]);
    tester.view.devicePixelRatio = dpr;
    tester.view.physicalSize = logical * dpr;
    await h.settle(2);
    h.container.read(routerProvider).go('/photos');
    await h.settle();

    expect(byId('screen.photos'), findsOneWidget);
    for (final item in items) {
      final finder = find.descendant(of: byId('photos.item.${item.id}'), matching: find.byType(Image));
      expect(finder, findsOneWidget, reason: item.id);
      final shown = tester.getSize(finder);
      final got = pictures.asked.where((p) => p.id == item.blobRef).last;
      expect(got.crop, isTrue);
      expect(got.width, (shown.width * dpr).ceil(), reason: '${logical.width} dp logical @$dpr: ${shown.width} dp cell');
      expect(got.height, (shown.height * dpr).ceil());
      expect(got.width!, lessThanOrEqualTo((shown.width * dpr).ceil()), reason: 'never larger than the shown cell');
    }
    await h.shutdown();
  }

  testWidgets('SPEC §12.5: wall grid asks for its 6-column cell size', (tester) async {
    final handle = tester.ensureSemantics();
    await expectRequestedAtCellSize(tester, logical: const Size(1920, 1080), dpr: 2, cols: 6);
    handle.dispose();
  });

  testWidgets('SPEC §12.5: phone grid asks for its 3-column cell size', (tester) async {
    final handle = tester.ensureSemantics();
    await expectRequestedAtCellSize(tester, logical: const Size(390, 844), dpr: 3, cols: 3);
    handle.dispose();
  });
}
