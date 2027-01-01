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

class _ToggleProvider implements RecipeProvider {
  bool fail = true;
  int calls = 0;

  @override
  String get id => 'toggle';
  @override
  String get displayName => 'Toggle';

  Future<List<RecipeData>> _answer() async {
    calls++;
    if (fail) throw StateError('offline');
    return const [RecipeData(id: 'toggle:1', source: 'toggle', sourceId: '1', title: 'New Mexican')];
  }

  @override
  Future<List<RecipeData>> search(RecipeQuery query) => _answer();
  @override
  Future<List<RecipeData>> random(int count, {String? tag}) => _answer();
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
    dir = await Directory.systemTemp.createTemp('dearth-recipes-discover-cache-test');
  });
  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  test('FR-RCP-04/M8: a catalog-only fallback after a provider failure is retried, not cached for 12 hours', () async {
    final fetcher = Fetcher(
      client: MockClient((_) async => http.Response('', 404)),
      maxRetries: 0,
      sleep: (_) async {},
    );
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, adminPassword: 'test-admin', jobsEnabled: false),
      inMemory: true,
      listen: false,
      fetcher: fetcher,
    );
    final toggle = _ToggleProvider();
    final integrations = _ProvidersIntegrations(
      kernel: hub.context.kernel,
      vault: hub.context.vault,
      config: hub.context.config,
      fetcher: fetcher,
      jobs: hub.context.jobs,
      providers: [toggle, CatalogRecipes()],
    );
    final service = RecipeService(integrations, fetcher);

    final degraded = await service.discover('cuisine', arg: 'Mexican', limit: 5);
    expect(toggle.calls, 1);
    expect(degraded, isNotEmpty);
    expect(degraded.every((r) => r.source == 'catalog'), isTrue, reason: 'the failing online source falls back to the catalog');

    toggle.fail = false;
    final recovered = await service.discover('cuisine', arg: 'Mexican', limit: 5);
    expect(toggle.calls, 2, reason: 'a failed catalog-only fallback is retried instead of cached for 12 hours');
    expect(recovered.map((r) => r.title), contains('New Mexican'));

    // A successful online answer keeps the long cache TTL.
    await service.discover('cuisine', arg: 'Mexican', limit: 5);
    expect(toggle.calls, 2, reason: 'a healthy feed answer is still cached');
  });
}
