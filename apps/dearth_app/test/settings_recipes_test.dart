import 'dart:convert';

import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/app_harness.dart';

class _TestApi extends Notifier<HubApi?> {
  @override
  HubApi? build() => null;
  void set(HubApi? api) => state = api;
}

final _testApiProvider = NotifierProvider<_TestApi, HubApi?>(_TestApi.new);

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

Map<String, Object?> _recipes() => {
      'recipes': [
        {'id': 'wikibooks', 'name': 'Wikibooks Cookbook', 'note': 'Community recipes', 'needsKey': false, 'hasKey': true, 'on': true},
      ],
    };

/// FR-RCP-13: Recipes reloads when the Hub client/admin state becomes ready
/// and offers a retry banner instead of spinning or failing silently.
void main() {
  testWidgets('FR-RCP-13: recipe sources load once the Hub API becomes ready', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, overrides: [hubApiProvider.overrideWith((ref) => ref.watch(_testApiProvider))]);
    h.container.read(routerProvider).go('/settings/recipes');
    await h.settle();
    expect(byId('recipes.source.wikibooks'), findsNothing);
    expect(find.textContaining('Recipe search runs on your Dearth Hub'), findsOneWidget);

    final api = HubApi(Uri.parse('http://hub.test'), token: 't', client: MockClient((req) async {
      if (req.url.path == '/api/admin/integrations') return _json(_recipes());
      return _json(const <String, Object?>{}, 404);
    }));
    addTearDown(api.close);
    h.container.read(_testApiProvider.notifier).set(api);
    await h.settle();
    expect(labelOf(tester, 'recipes.source.wikibooks'), startsWith('Wikibooks Cookbook, On'));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-RCP-13: an integration load error shows a retry banner and Try again re-fetches', (tester) async {
    final handle = tester.ensureSemantics();
    var calls = 0;
    final api = HubApi(Uri.parse('http://hub.test'), token: 't', client: MockClient((req) async {
      if (req.url.path == '/api/admin/integrations') {
        calls++;
        if (calls == 1) return _json({'error': 'boom', 'message': 'The integration registry is busy'}, 503);
        return _json(_recipes());
      }
      return _json(const <String, Object?>{}, 404);
    }));
    addTearDown(api.close);
    final h = await AppHarness.demo(tester, overrides: [hubApiProvider.overrideWithValue(api)]);
    h.container.read(routerProvider).go('/settings/recipes');
    await h.settle();
    expect(byId('recipes.error'), findsOneWidget);
    expect(labelOf(tester, 'recipes.error'), contains('Couldn’t load recipe sources'));
    expect(byId('recipes.retry'), findsOneWidget);
    expect(byId('recipes.source.wikibooks'), findsNothing);

    await tester.tap(byId('recipes.retry'));
    await h.settle();
    expect(byId('recipes.error'), findsNothing);
    expect(labelOf(tester, 'recipes.source.wikibooks'), startsWith('Wikibooks Cookbook, On'));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-RCP-13: granting admin through Welcome makes Recipes load without reopening Settings', (tester) async {
    final handle = tester.ensureSemantics();
    final api = HubApi(Uri.parse('http://hub.test'), token: 't', client: MockClient((req) async {
      if (req.url.path == '/api/admin/integrations') return _json(_recipes());
      return _json(const <String, Object?>{}, 404);
    }));
    addTearDown(api.close);
    final h = await AppHarness.boot(tester, overrides: [
      initialSessionProvider.overrideWithValue(
        const Session(mode: SessionMode.hub, hubUrl: 'http://hub.test', deviceId: 'd-display', token: 't', role: DeviceRole.kitchen, admin: false, deviceName: 'Display'),
      ),
      hubApiProvider.overrideWithValue(api),
      syncClientProvider.overrideWithValue(null),
    ]);
    final seed = Mutator(store: SyncStore(h.db), clock: HlcClock('seed'), sink: (_) async {});
    await tester.runAsync(() => seed.commit([
          seed.makeOp('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'color': 0, 'emoji': '👩', 'sort_key': 'a'}),
        ]));
    await h.settle(30);
    h.container.read(routerProvider).go('/settings/recipes');
    await h.settle();
    expect(byId('recipes.source.wikibooks'), findsNothing);
    expect(find.textContaining('set from the Hub’s admin display'), findsOneWidget);

    await tester.runAsync(() => h.container.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd-display', role: DeviceRole.kitchen, admin: true));
    await h.settle();
    expect(labelOf(tester, 'recipes.source.wikibooks'), startsWith('Wikibooks Cookbook, On'));
    await h.shutdown();
    handle.dispose();
  });
}
