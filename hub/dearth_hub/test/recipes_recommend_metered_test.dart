import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_hub/src/recipes_service.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

class _ProvidersIntegrations extends Integrations {
  _ProvidersIntegrations({
    required super.kernel,
    required super.vault,
    required super.config,
    required super.fetcher,
    required super.jobs,
    required this.providers,
  });

  final List<RecipeProvider> providers;

  @override
  Future<List<RecipeProvider>> recipeProviders() async => providers;
}

class _CountingProvider implements RecipeProvider {
  _CountingProvider(this.id);
  @override
  final String id;
  int calls = 0;

  @override
  String get displayName => id;

  @override
  Future<List<RecipeData>> search(RecipeQuery query) async {
    calls++;
    return [
      RecipeData(id: '$id:1', source: id, sourceId: '1', title: 'Free spinach dish', ingredients: const [
        Ingredient(raw: '1 cup spinach', name: 'spinach', key: 'spinach'),
      ]),
    ];
  }

  @override
  Future<List<RecipeData>> random(int count, {String? tag}) async => const [];
  @override
  Future<RecipeData?> lookup(String sourceId) async => null;
  @override
  Future<List<String>> cuisines() async => const [];
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late DearthHub hub;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-recipes-recommend-test');
  });
  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  test('FR-RCP-09/M5: recommend never calls Spoonacular or spends its points', () async {
    var spoonRequests = 0;
    final fetcher = Fetcher(
      client: MockClient((req) async {
        if (req.url.host == 'spoonacular.test') {
          spoonRequests++;
          return http.Response(jsonEncode({'results': <Object?>[]}), 200, headers: {'content-type': 'application/json'});
        }
        return http.Response('', 404);
      }),
      maxRetries: 0,
      sleep: (_) async {},
    );
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, adminPassword: 'test-admin', jobsEnabled: false),
      inMemory: true,
      listen: false,
      fetcher: fetcher,
    );
    final spoon = Spoonacular(fetcher, 'key', base: Uri.parse('https://spoonacular.test'));
    final free = _CountingProvider('free');
    final integrations = _ProvidersIntegrations(
      kernel: hub.context.kernel,
      vault: hub.context.vault,
      config: hub.context.config,
      fetcher: fetcher,
      jobs: hub.context.jobs,
      providers: [spoon, free],
    );
    final service = RecipeService(integrations, fetcher);
    final plan = [
      const RecipeData(
        id: 'planned',
        source: 'box',
        title: 'Spinach plan',
        ingredients: [Ingredient(raw: '1 cup spinach', name: 'spinach', key: 'spinach')],
      ),
    ];
    final ranked = await service.recommend(plan);
    expect(spoonRequests, 0, reason: 'recommend must not spend Spoonacular daily points');
    expect(spoon.budget.used, 0);
    expect(free.calls, 1, reason: 'unmetered sources still answer the plan');
    expect(ranked.map((r) => r.recipe.title), contains('Free spinach dish'));
  });
}
