import 'dart:async';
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

  Future<List<RecipeData>> _run() async {
    calls++;
    return [
      RecipeData(id: '$id:1', source: id, sourceId: '1', title: 'Recipe from $id'),
    ];
  }

  @override
  Future<List<RecipeData>> search(RecipeQuery query) => _run();
  @override
  Future<List<RecipeData>> random(int count, {String? tag}) => _run();
  @override
  Future<RecipeData?> lookup(String sourceId) async => null;
  @override
  Future<List<String>> cuisines() async => const [];
}

class _HangingProvider implements RecipeProvider {
  int calls = 0;
  final _never = Completer<void>();

  @override
  String get id => 'hanging';
  @override
  String get displayName => 'Hanging';

  Future<List<RecipeData>> _hang() async {
    calls++;
    await _never.future;
    return const [];
  }

  @override
  Future<List<RecipeData>> search(RecipeQuery query) => _hang();
  @override
  Future<List<RecipeData>> random(int count, {String? tag}) => _hang();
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
    dir = await Directory.systemTemp.createTemp('dearth-recipes-service-test');
  });
  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  Future<Fetcher> start(Future<http.Response> Function(http.Request) handler) async {
    final fetcher = Fetcher(client: MockClient(handler), maxRetries: 0, sleep: (_) async {});
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, adminPassword: 'test-admin', jobsEnabled: false),
      inMemory: true,
      listen: false,
      fetcher: fetcher,
    );
    return fetcher;
  }

  RecipeService service(Fetcher fetcher, List<RecipeProvider> providers, {Duration deadline = const Duration(seconds: 1), Duration providerTimeout = const Duration(milliseconds: 500)}) {
    final integrations = _ProvidersIntegrations(
      kernel: hub.context.kernel,
      vault: hub.context.vault,
      config: hub.context.config,
      fetcher: fetcher,
      jobs: hub.context.jobs,
      providers: providers,
    );
    return RecipeService(integrations, fetcher, discoverDeadline: deadline, discoverProviderTimeout: providerTimeout);
  }

  test('HUB-8: discovery stops at the first free success and never calls later or metered providers', () async {
    final asked = <String>[];
    final fetcher = await start((req) async {
      asked.add('${req.url.host}${req.url.path}');
      if (req.url.host == 'themealdb.test') {
        return http.Response(
          jsonEncode({
            'meals': [
              {
                'idMeal': '1',
                'strMeal': 'Soup',
                'strArea': 'American',
                'strCategory': 'Starter',
                'strInstructions': 'Boil water and serve.',
                'strIngredient1': 'Water',
                'strMeasure1': '1 cup',
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (req.url.host == 'recipeapi.test') {
        return http.Response(jsonEncode({'data': <Object?>[]}), 200, headers: {'content-type': 'application/json'});
      }
      return http.Response('', 404);
    });
    final free = TheMealDb(fetcher, base: Uri.parse('https://themealdb.test'));
    final metered = RecipeApiIo(fetcher, 'key', base: Uri.parse('https://recipeapi.test'));
    final later = _CountingProvider('later');
    final result = await service(fetcher, [metered, free, later]).discover('surprise', limit: 5);
    expect(result.map((r) => r.title), contains('Soup'));
    expect(later.calls, 0, reason: 'a later provider is not called after the first success');
    expect(metered.budget.used, 0);
    expect(asked.where((a) => a.startsWith('recipeapi.test')), isEmpty, reason: 'no metered quota was spent');
  });

  test('HUB-8: a hanging provider is bounded by the overall discovery deadline', () async {
    final fetcher = await start((_) async => http.Response('', 404));
    final hanging = _HangingProvider();
    final recipes = service(
      fetcher,
      [hanging],
      deadline: const Duration(milliseconds: 120),
      providerTimeout: const Duration(milliseconds: 60),
    );
    final watch = Stopwatch()..start();
    final result = await recipes.discover('surprise', limit: 5);
    watch.stop();
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 700)));
    expect(hanging.calls, 1);
    expect(result, isNotEmpty, reason: 'the bundled catalog fills in after a slow source');
  });

  test('HUB-8: one seasonal feed shares one deadline instead of three chained timeouts', () async {
    final fetcher = await start((_) async => http.Response('', 404));
    final hanging = _HangingProvider();
    final recipes = service(
      fetcher,
      [hanging],
      deadline: const Duration(milliseconds: 120),
      providerTimeout: const Duration(milliseconds: 80),
    );
    final watch = Stopwatch()..start();
    await recipes.discover('seasonal', month: 7);
    watch.stop();
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 700)));
    expect(hanging.calls, lessThanOrEqualTo(2), reason: 'the third ingredient sees the feed deadline already spent');
  });
}
