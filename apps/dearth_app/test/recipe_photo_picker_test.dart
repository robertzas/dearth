import 'dart:convert';

import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/pictures/hub_pictures.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/features/meals/meals_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

/// A tiny stand-in Hub picture provider so the picker's thumbnails resolve
/// without touching the network.
class _Pictures extends HubPictures {
  _Pictures() : super(HubApi(Uri.parse('http://hub.invalid')), null);

  @override
  ImageProvider image(HubPicture picture) => MemoryImage(
        base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='),
      );
}

/// FR-RCP-01: the recipe editor's photo picker reads the family photo library
/// straight from the database, not through a paused grid provider.
void main() {
  const sha = 'a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90';

  testWidgets('FR-RCP-01: a recipe can pick a family photo even when the Photos grid was never opened', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, overrides: [hubPicturesProvider.overrideWithValue(_Pictures())]);
    await h.write((w) => [
          w.op('photo_sources', 'src-nas', {'kind': 'folder', 'name': 'Family NAS', 'enabled': true}),
          w.op('photo_items', 'ph-lake', {'source_id': 'src-nas', 'blob_ref': sha, 'width': 1600, 'height': 1000}),
        ]);
    h.container.read(routerProvider).go('/meals');
    await h.settle();
    h.container.read(mealsTabProvider.notifier).show(MealsTab.box);
    await h.settle();
    await tester.tap(byId('box.new'));
    await h.settle();
    expect(byId('recipe.editor'), findsOneWidget);
    await tester.tap(byId('recipe.editor.photo'));
    await h.settle();
    expect(byId('recipe.photo.sheet'), findsOneWidget);
    expect(byId('recipe.photo.ph-lake'), findsOneWidget, reason: 'the photo library was read from the database');
    await tester.tap(byId('recipe.photo.ph-lake'));
    await h.settle();
    expect(byId('recipe.photo.sheet'), findsNothing);
    expect(byId('recipe.editor.nophoto'), findsOneWidget, reason: 'picking the photo sets it on the recipe');
    await h.shutdown();
    handle.dispose();
  });
}
