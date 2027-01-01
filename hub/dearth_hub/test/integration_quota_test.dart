import 'dart:io';

import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

class _FlakyStore extends JobStore {
  _FlakyStore(super.db);
  int failures = 0;
  int writes = 0;

  @override
  Future<void> write(String id, {Map<String, Object?>? data, int? lastRunMs, int? lastOkMs, String? lastError, bool clearError = false}) async {
    writes++;
    if (failures > 0) {
      failures--;
      throw StateError('disk temporarily unavailable');
    }
    return super.write(id, data: data, lastRunMs: lastRunMs, lastOkMs: lastOkMs, lastError: lastError, clearError: clearError);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('dearth-quota-test'));
  tearDown(() => dir.delete(recursive: true));

  test('HUB-8: a failed quota write is retried and flush waits until it succeeds', () async {
    final db = openHubDatabase(inMemory: true);
    addTearDown(db.close);
    final kernel = await HubKernel.open(db);
    final store = _FlakyStore(db)..failures = 1;
    final integrations = Integrations(
      kernel: kernel,
      vault: SecretVault(db, 'a' * 64),
      config: HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', adminPassword: 'test-admin', jobsEnabled: false),
      fetcher: Fetcher(client: MockClient((_) async => http.Response('{}', 200)), maxRetries: 0, sleep: (_) async {}),
      jobs: store,
    );
    await integrations.recipeProviders();
    integrations.recipeQuotas['recipeapi']!.spend(1);

    var flushed = false;
    final future = integrations.flush().then((_) => flushed = true);
    await Future<void>.delayed(Duration.zero);
    expect(flushed, isFalse, reason: 'flush waits for the retried quota write');
    await future.timeout(const Duration(seconds: 3));
    expect(flushed, isTrue);
    expect(store.failures, 0);
    expect(store.writes, greaterThanOrEqualTo(2));
    final saved = await store.data('recipes:quota');
    expect(saved['recipeapi'], containsPair('used', 1));
  });
}
