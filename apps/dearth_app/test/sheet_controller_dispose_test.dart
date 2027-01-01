import 'dart:convert';

import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/features/meals/meals_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart' show EditableText;

import 'support/app_harness.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

/// M1: sheets must keep their text controllers alive until the closing
/// animation unmounts their fields (showDSheet disposeAfter).
void main() {
  testWidgets('M1: the location sheet disposes its query controller after the closing animation', (tester) async {
    final handle = tester.ensureSemantics();
    final api = HubApi(Uri.parse('http://hub.test'), token: 't', client: MockClient((req) async {
      if (req.url.path == '/api/geo/search') {
        return _json([
          {'lat': 39.71, 'lon': -104.7, 'label': 'Aurora, CO', 'timezone': 'America/Denver', 'postalCode': '80018', 'countryCode': 'US'},
        ]);
      }
      return _json(const <String, Object?>{}, 404);
    }));
    addTearDown(api.close);
    final h = await AppHarness.demo(tester, overrides: [hubApiProvider.overrideWithValue(api)]);
    h.container.read(routerProvider).go('/settings/household');
    await h.settle();
    await tester.ensureVisible(byId('household.location'));
    await h.settle();
    await tester.tap(byId('household.location'));
    await h.settle();
    expect(byId('household.location.sheet'), findsOneWidget);
    await tester.enterText(find.descendant(of: byId('location.query'), matching: find.byType(EditableText)), '80018');
    await tester.tap(find.text('Search'));
    await h.settle();
    expect(byId('location.result'), findsOneWidget);
    await tester.tap(byId('location.result'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await h.settle();
    expect(h.container.read(householdProvider).value?.locationLabel, 'Aurora, CO');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('M1: the household name prompt disposes its controller after the closing animation', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/settings/household');
    await h.settle();
    await tester.ensureVisible(byId('household.name'));
    await h.settle();
    await tester.tap(byId('household.name'));
    await h.settle();
    await tester.enterText(find.byType(EditableText).last, 'The Loves');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await h.settle();
    expect(h.container.read(householdProvider).value?.name, 'The Loves');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('M1: the recipe import sheet disposes its URL controller after the closing animation', (tester) async {
    final handle = tester.ensureSemantics();
    var importedUrl = '';
    final api = HubApi(Uri.parse('http://hub.test'), token: 't', client: MockClient((req) async {
      if (req.url.path == '/api/recipes/import') {
        importedUrl = (jsonDecode(req.body) as Map<String, Object?>)['url'] as String;
        return _json({'id': 'web:1', 'source': 'web', 'sourceId': '1', 'title': 'Imported Soup', 'ingredients': const <Object?>[], 'steps': const <Object?>[]});
      }
      return _json(const <String, Object?>{}, 404);
    }));
    addTearDown(api.close);
    final h = await AppHarness.demo(tester, overrides: [hubApiProvider.overrideWithValue(api)]);
    h.container.read(routerProvider).go('/meals');
    await h.settle();
    h.container.read(mealsTabProvider.notifier).show(MealsTab.box);
    await h.settle();
    await tester.tap(byId('box.import'));
    await h.settle();
    expect(byId('box.import.sheet'), findsOneWidget);
    await tester.enterText(find.descendant(of: byId('box.import.url'), matching: find.byType(EditableText)), 'https://example.com/soup');
    await tester.tap(byId('box.import.go'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await h.settle(30);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(importedUrl, 'https://example.com/soup');
    final rows = await tester.runAsync(() => h.db.select(h.db.recipes).get());
    expect(rows!.map((r) => r.title), contains('Imported Soup'));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('M1: the recipe photo-link sheet disposes its controller after the closing animation', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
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
    await tester.enterText(find.descendant(of: byId('recipe.photo.link'), matching: find.byType(EditableText)), 'https://example.com/soup.jpg');
    await tester.tap(byId('recipe.photo.uselink'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await h.settle();
    expect(byId('recipe.editor.nophoto'), findsOneWidget, reason: 'the chosen link is applied to the recipe');
    await h.shutdown();
    handle.dispose();
  });
}
