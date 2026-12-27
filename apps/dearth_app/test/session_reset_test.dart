import 'dart:io';

import 'package:dearth_app/core/boot_log.dart';
import 'package:dearth_app/core/pictures/picture_store.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/solo/built_in_hub.dart';
import 'package:dearth_app/main.dart' show openDearth;
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

class _Vault implements TokenVault {
  final entries = <String, String>{};
  bool failingWrite = false;
  bool failingDelete = false;

  @override
  Future<String?> read(String key) async => entries[key];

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

class _FailingPictures extends PictureStore {
  _FailingPictures() : super(() async => '/nonexistent');

  @override
  Future<void> clear() async => throw StateError('picture cache failed');
}

Session _paired(String token) => Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: token, deviceName: 'Kitchen');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('SEC-9/P2: a token-less save succeeds when the keystore delete fails', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final vault = _Vault();
    final store = SessionStore(db, secure: true, vault: vault);
    await store.save(_paired('old'));
    expect(vault.entries.values, ['old']);

    vault.failingDelete = true;
    await store.save(const Session());
    expect(await store.load(), const Session());
    expect(await db.kvGet('session.token'), isNull);
  });

  test('SEC-9/P2: reset clears the in-memory session and local data even when keystore delete and picture clear fail', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final vault = _Vault();
    final store = SessionStore(db, secure: true, vault: vault);
    await store.save(_paired('old'));
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('notes', 'n1', {'body': 'local'});
    final c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('dtest'),
      sessionStoreProvider.overrideWith((ref) => store),
      initialSessionProvider.overrideWithValue(_paired('old')),
      hubApiProvider.overrideWithValue(null),
      pictureStoreProvider.overrideWithValue(_FailingPictures()),
    ]);
    addTearDown(c.dispose);
    expect(c.read(sessionProvider).isHub, isTrue);

    vault.failingDelete = true;
    await c.read(sessionProvider.notifier).reset();
    expect(c.read(sessionProvider), const Session());
    expect(c.read(sessionProvider).storageIssue, isNull);
    expect(await SyncStore(db).readRow('notes', 'n1'), isNull, reason: 'local tables are wiped');
    expect(await store.load(), const Session());
  });

  test('SEC-9/P2: boot reset with a failing keystore delete still opens to onboarding', () async {
    final dir = Directory.systemTemp.createTempSync('dearth-boot-reset-vault-');
    final hubDir = Directory('${dir.path}/hub')..createSync(recursive: true);
    File('${hubDir.path}/secret.key').writeAsStringSync('old');
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    bootDirOverride = dir.path;
    builtInHubDirOverride = hubDir.path;
    var deleteCalls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        if (call.method == 'delete') {
          deleteCalls++;
          throw PlatformException(code: 'KeyStoreException');
        }
        return null;
      },
    );
    addTearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), null);
      await BuiltInHub.erase();
      builtInHubDirOverride = null;
      bootDirOverride = null;
      debugDefaultTargetPlatformOverride = previousPlatform;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    final container = await openDearth(reset: true, openDb: () => DearthDb(NativeDatabase.memory()));
    final session = container.read(sessionProvider);
    expect(session.isReady, isFalse);
    expect(session.storageIssue, isNull);
    expect(hubDir.existsSync(), isFalse);
    expect(deleteCalls, greaterThan(0), reason: 'the reset exercised the failing keystore delete');
    final db = container.read(dbProvider);
    container.dispose();
    await db.close();
  });

  test('SEC-9/P2: a failed Welcome identity save is retried on the next matching Welcome', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final vault = _Vault();
    final store = SessionStore(db, secure: true, vault: vault);
    const initial = Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: 'old', role: DeviceRole.kidRoom, deviceName: 'Kitchen');
    await store.save(initial);
    final c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('dtest'),
      sessionStoreProvider.overrideWith((ref) => store),
      initialSessionProvider.overrideWithValue(initial),
    ]);
    addTearDown(c.dispose);

    vault.failingWrite = true;
    await c.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd1', role: DeviceRole.kitchen, admin: true);
    expect(c.read(sessionProvider).role, DeviceRole.kitchen, reason: 'in-memory ACL is current');
    expect((await store.load()).role, DeviceRole.kidRoom, reason: 'persistence failed');

    vault.failingWrite = false;
    await c.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd1', role: DeviceRole.kitchen, admin: true);
    final stored = await store.load();
    expect((stored.role, stored.admin), (DeviceRole.kitchen, true), reason: 'matching Welcome retries persistence');
  });

  test('SEC-9/P2: eraseAndUnpair erases built-in Solo Hub data and local tables', () async {
    final dir = Directory.systemTemp.createTempSync('dearth-solo-erase-');
    final hubDir = Directory('${dir.path}/hub')..createSync(recursive: true);
    File('${hubDir.path}/dearth.db').writeAsStringSync('solo data');
    builtInHubDirOverride = hubDir.path;
    addTearDown(() {
      builtInHubDirOverride = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('notes', 'n1', {'body': 'local'});
    final vault = _Vault();
    final c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('dtest'),
      sessionStoreProvider.overrideWith((ref) => SessionStore(db, secure: true, vault: vault)),
      initialSessionProvider.overrideWithValue(
        const Session(mode: SessionMode.solo, hubUrl: 'http://127.0.0.1:8787', deviceId: 'd1', token: 'tok', deviceName: 'Kitchen'),
      ),
      hubApiProvider.overrideWithValue(null),
      syncClientProvider.overrideWithValue(null),
      pictureStoreProvider.overrideWithValue(_FailingPictures()),
    ]);
    addTearDown(c.dispose);
    await c.read(sessionProvider.notifier).eraseAndUnpair();
    expect(hubDir.existsSync(), isFalse, reason: 'the built-in Hub data is erased');
    expect(c.read(sessionProvider), const Session());
    expect(await SyncStore(db).readRow('notes', 'n1'), isNull);
    expect(vault.entries, isEmpty);
  });

  testWidgets('SEC-9/P2: recovery erase removes built-in Solo Hub data and lands on onboarding', (tester) async {
    final handle = tester.ensureSemantics();
    final dir = Directory.systemTemp.createTempSync('dearth-solo-recovery-');
    final hubDir = Directory('${dir.path}/hub')..createSync(recursive: true);
    File('${hubDir.path}/dearth.db').writeAsStringSync('solo data');
    File('${hubDir.path}/secret.key').writeAsStringSync('solo secret');
    builtInHubDirOverride = hubDir.path;
    addTearDown(() {
      builtInHubDirOverride = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    const solo = Session(
      mode: SessionMode.solo,
      hubUrl: 'http://127.0.0.1:8787',
      deviceId: 'd1',
      deviceName: 'Kitchen',
      storageIssue: SessionStorageIssue.unreadable,
    );
    final h = await AppHarness.boot(tester, overrides: [
      initialSessionProvider.overrideWithValue(solo),
      syncClientProvider.overrideWithValue(null),
      pictureStoreProvider.overrideWithValue(_FailingPictures()),
    ]);
    await h.settle();
    expect(byId('screen.recover'), findsOneWidget);

    await tester.tap(byId('recover.erase'));
    await h.settle(5);
    await tester.tap(byId('dialog.confirm.ok'));
    // Recovery erasure does real filesystem work: pump real time while the
    // widget's future settles so this never stalls in the fake-async zone.
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
      if (!hubDir.existsSync() && byId('screen.onboarding').evaluate().isNotEmpty) break;
    }
    expect(hubDir.existsSync(), isFalse, reason: 'the built-in Hub data is part of the erased local copy');
    expect(h.container.read(sessionProvider).isReady, isFalse);
    expect(h.container.read(sessionProvider).storageIssue, isNull);
    expect(byId('screen.onboarding'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  }, timeout: const Timeout(Duration(seconds: 30)));
}
