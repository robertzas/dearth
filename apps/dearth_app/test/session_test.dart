import 'package:dearth_app/core/session.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show ApplyInterceptor, BatchedStatements, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Android's keystore as the plugin's channel shows it. [refusing] lists the
/// calls that fail, the way a keystore with a broken key does.
class _Keystore {
  _Keystore() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        if (refusing.contains(call.method)) throw PlatformException(code: 'KeyStoreException');
        final args = call.arguments as Map<Object?, Object?>;
        final key = args['key'] as String?;
        switch (call.method) {
          case 'read':
            return entries[key];
          case 'write':
            entries[key!] = args['value']! as String;
          case 'delete':
            entries.remove(key);
        }
        return null;
      },
    );
  }

  final entries = <String, String>{};
  Set<String> refusing = {};
}

/// Injectable fake secure storage for VM tests (no platform channel).
class _Vault implements TokenVault {
  final entries = <String, String>{};
  bool failingRead = false;
  bool failingWrite = false;
  bool failingDelete = false;

  @override
  Future<String?> read(String key) async {
    if (failingRead) throw StateError('keystore read failed');
    return entries[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (failingWrite) throw StateError('keystore write failed');
    entries[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failingDelete) throw StateError('keystore delete failed');
    entries.remove(key);
  }
}

/// Fails database deletes/batches to exercise session rollback and migration.
class _Failures extends QueryInterceptor {
  bool failTokenDelete = false;
  bool failNextBatch = false;

  @override
  Future<int> runDelete(QueryExecutor executor, String statement, List<Object?> args) {
    if (failTokenDelete && statement.contains('kv_entries') && args.contains('session.token')) {
      throw StateError('db delete failed');
    }
    return super.runDelete(executor, statement, args);
  }

  @override
  Future<void> runBatched(QueryExecutor executor, BatchedStatements statements) {
    if (failNextBatch) {
      failNextBatch = false;
      throw StateError('db batch failed');
    }
    return super.runBatched(executor, statements);
  }
}

Session _paired(String token) => Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: token, deviceName: 'Kitchen');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DearthDb db;
  late _Failures failures;
  late _Keystore keystore;
  late _Vault vault;
  setUp(() {
    failures = _Failures();
    db = DearthDb(NativeDatabase.memory().interceptWith(failures));
    keystore = _Keystore();
    vault = _Vault();
  });
  tearDown(() => db.close());

  SessionStore store() => SessionStore(db, secure: true, vault: vault);

  Future<void> seedLegacy() async {
    await db.kvSet('session.mode', SessionMode.hub.name);
    await db.kvSet('session.hub', 'http://hub.lan:8080');
    await db.kvSet('session.device', 'd1');
    await db.kvSet('session.role', DeviceRole.kitchen);
    await db.kvSet('session.admin', 'false');
    await db.kvSet('session.name', 'Kitchen');
    await db.kvSet('session.token', 'legacy');
  }

  test('SEC-9: the token is kept in the keystore, not in the database', () async {
    await store().save(_paired('one'));

    expect(vault.entries.values, ['one']);
    expect(await db.kvGet('session.token'), isNull);
    expect(await store().load(), _paired('one'));
  });

  test('SEC-9: the default FlutterTokenVault uses the platform keystore channel', () async {
    final platform = SessionStore(db, secure: true);
    await platform.save(_paired('one'));
    expect(keystore.entries.values, ['one']);
    expect(await db.kvGet('session.token'), isNull);
    expect(await platform.load(), _paired('one'));
  });

  test('SEC-9: a keystore write failure fails closed instead of storing the token in plaintext', () async {
    vault.failingWrite = true;
    await expectLater(store().save(_paired('one')), throwsA(isA<StateError>()));
    expect(vault.entries, isEmpty);
    expect(await db.kvGet('session.token'), isNull);
    expect((await store().load()).token, isNull, reason: 'never falls back to plaintext');
    expect((await store().load()).storageIssue, isNull, reason: 'nothing was paired yet');
  });

  test('SEC-9: a failed save rolls metadata back to match the old keystore token', () async {
    await store().save(_paired('old'));
    vault.failingWrite = true;
    await expectLater(
      store().save(_paired('new').copyWith(hubUrl: 'http://other.lan:8080', deviceId: 'd2', role: DeviceRole.kidRoom)),
      throwsA(isA<StateError>()),
    );
    expect(vault.entries.values, ['old'], reason: 'new token was not stored');
    expect(await store().load(), _paired('old'), reason: 'hub URL, device and role stay with the old token');
  });

  test('SEC-9: a failed metadata batch leaves the previous session and token intact', () async {
    await store().save(_paired('old'));
    failures.failNextBatch = true;
    await expectLater(store().save(_paired('new').copyWith(hubUrl: 'http://other.lan:8080')), throwsA(anything));
    expect(vault.entries.values, ['old'], reason: 'keystore was not touched before the batch failed');
    expect(await store().load(), _paired('old'));
  });

  test('SEC-9: a keystore read failure is distinct from no session and fails closed', () async {
    await seedLegacy();
    vault.failingRead = true;
    final loaded = await store().load();
    expect(loaded.token, isNull, reason: 'never falls back to plaintext');
    expect(loaded.storageIssue, SessionStorageIssue.unreadable);
    expect(loaded.isReady, isFalse);
    expect(await db.kvGet('session.token'), 'legacy', reason: 'kept for a retry of the migration');
    expect(await store().load().then((s) => s.token), isNull, reason: 'still unreadable');
  });

  test('SEC-9: a legacy DB token is migrated once and plaintext is removed', () async {
    await seedLegacy();
    final loaded = await store().load();
    expect(loaded.token, 'legacy');
    expect(loaded.storageIssue, isNull);
    expect(vault.entries.values, ['legacy'], reason: 'migrated to the keystore');
    expect(await db.kvGet('session.token'), isNull, reason: 'legacy copy deleted');

    vault.failingRead = true;
    final unreadable = await store().load();
    expect(unreadable.token, isNull, reason: 'unreadable keystore fails closed');
    expect(unreadable.storageIssue, SessionStorageIssue.unreadable);
  });

  test('SEC-9: migration keeps the written token when legacy cleanup fails, then retries cleanup', () async {
    await seedLegacy();
    failures.failTokenDelete = true;
    final first = await store().load();
    expect(first.token, 'legacy', reason: 'the keystore write succeeded even though DB delete failed');
    expect(first.storageIssue, isNull);
    expect(vault.entries.values, ['legacy']);
    expect(await db.kvGet('session.token'), 'legacy', reason: 'delete failed this launch');

    failures.failTokenDelete = false;
    final second = await store().load();
    expect(second.token, 'legacy');
    expect(await db.kvGet('session.token'), isNull, reason: 'next load retries and removes plaintext');
  });

  test('SEC-9: a legacy migration write failure leaves plaintext for retry and reports unreadable', () async {
    await seedLegacy();
    vault.failingWrite = true;
    final loaded = await store().load();
    expect(loaded.token, isNull);
    expect(loaded.storageIssue, SessionStorageIssue.unreadable);
    expect(await db.kvGet('session.token'), 'legacy');
    expect(vault.entries, isEmpty);
  });

  test('SEC-9: a keystore token wins over a stale database token and cleans it up', () async {
    await store().save(_paired('old'));
    vault.failingWrite = true;
    await expectLater(store().save(_paired('new')), throwsA(isA<StateError>()));
    await db.kvSet('session.token', 'stale-plaintext');
    failures.failTokenDelete = true;
    expect((await store().load()).token, 'old', reason: 'keystore is authoritative');
    expect(await db.kvGet('session.token'), 'stale-plaintext');
    failures.failTokenDelete = false;
    expect((await store().load()).token, 'old');
    expect(await db.kvGet('session.token'), isNull, reason: 'stale plaintext removed on the next load');
  });

  test('SEC-9/ARCH-13: saving writes non-token session fields in one batch and clears the legacy token', () async {
    await store().save(_paired('one'));
    expect(vault.entries.values, ['one']);
    expect(await db.kvGet('session.token'), isNull);
    expect((await store().load()).hubUrl, 'http://hub.lan:8080');
    final updated = _paired('one').copyWith(deviceId: 'd2', token: 'two');
    await store().save(updated);
    expect((await store().load()).deviceId, 'd2');
    expect((await store().load()).token, 'two');
  });
}
