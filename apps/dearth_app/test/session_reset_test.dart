import 'dart:async';
import 'dart:io';

import 'package:dearth_app/app/app.dart';
import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/boot_log.dart';
import 'package:dearth_app/core/env.dart';
import 'package:dearth_app/core/pictures/picture_store.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/solo/built_in_hub.dart';
import 'package:dearth_app/core/sound.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/core/sync/sync_client.dart';
import 'package:dearth_app/main.dart' show openDearth;
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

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

class _ThrowingWipeStore extends SessionStore {
  _ThrowingWipeStore(super.db) : super(secure: false);

  @override
  Future<void> wipe() async => throw StateError('wipe failed');
}

class _GatedThrowingWipeStore extends SessionStore {
  _GatedThrowingWipeStore(super.db) : super(secure: false);
  final entered = Completer<void>();
  final gate = Completer<void>();

  @override
  Future<void> wipe() async {
    if (!entered.isCompleted) entered.complete();
    await gate.future;
    throw StateError('wipe failed');
  }
}

class _ThrowingStopSync extends SyncClient {
  _ThrowingStopSync(DearthDb db)
      : super(
          db: db,
          store: SyncStore(db),
          clock: HlcClock('test'),
          api: HubApi(Uri.parse('http://hub.test')),
          token: 't',
          appVersion: 'test',
          platform: 'test',
        );

  @override
  Future<void> stop() async => throw StateError('sync stop failed');
}

class _OrderStore extends SessionStore {
  _OrderStore(super.db, this.events) : super(secure: false);
  final List<String> events;

  @override
  Future<void> wipe() async {
    events.add('wipe');
    await super.wipe();
  }
}

class _OrderSync extends SyncClient {
  _OrderSync(DearthDb db, this.events)
      : super(
          db: db,
          store: SyncStore(db),
          clock: HlcClock('test'),
          api: HubApi(Uri.parse('http://hub.test')),
          token: 't',
          appVersion: 'test',
          platform: 'test',
        );
  final List<String> events;

  @override
  Future<void> stop() async {
    events.add('stop');
    await super.stop();
  }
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

  test('SEC-9/P2: reset surfaces a failed built-in Hub erase and keeps the session and local copy for retry', () async {
    final dir = Directory.systemTemp.createTempSync('dearth-solo-erase-fail-');
    final hubDir = Directory('${dir.path}/hub')..createSync(recursive: true);
    File('${hubDir.path}/dearth.db').writeAsStringSync('solo data');
    builtInHubDirOverride = hubDir.path;
    addTearDown(() {
      if (!Platform.isWindows && hubDir.existsSync()) {
        Process.runSync('chmod', ['700', hubDir.path]);
      }
      builtInHubDirOverride = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    expect(Process.runSync('chmod', ['500', hubDir.path]).exitCode, 0);
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = SessionStore(db, secure: false);
    const paired = Session(mode: SessionMode.solo, hubUrl: 'http://127.0.0.1:8787', deviceId: 'd1', token: 'tok', deviceName: 'Kitchen');
    await store.save(paired);
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('notes', 'n1', {'body': 'local'});
    final c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('dtest'),
      sessionStoreProvider.overrideWith((ref) => store),
      initialSessionProvider.overrideWithValue(paired),
      hubApiProvider.overrideWithValue(null),
      syncClientProvider.overrideWithValue(null),
      pictureStoreProvider.overrideWithValue(null),
    ]);
    addTearDown(c.dispose);

    await expectLater(c.read(sessionProvider.notifier).reset(), throwsA(isA<FileSystemException>()));
    expect(c.read(sessionProvider), paired, reason: 'the session stays until the Solo Hub data is really deleted');
    expect(await SyncStore(db).readRow('notes', 'n1'), isNotNull, reason: 'local tables are kept with the session so the user can retry');
    expect(await store.load(), paired, reason: 'persisted session matches the kept in-memory session');
    expect(hubDir.existsSync(), isTrue, reason: 'the built-in Hub directory could not be deleted in this setup');
  }, skip: Platform.isWindows);

  test('SEC-9/P2: reset refuses to clear the session when wipe fails and does not leak the reset guard', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = _ThrowingWipeStore(db);
    const paired = Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: 'old', deviceName: 'Kitchen');
    await store.save(paired);
    final c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('dtest'),
      sessionStoreProvider.overrideWith((ref) => store),
      initialSessionProvider.overrideWithValue(paired),
      hubApiProvider.overrideWithValue(null),
      syncClientProvider.overrideWithValue(null),
      pictureStoreProvider.overrideWithValue(null),
    ]);
    addTearDown(c.dispose);

    await expectLater(c.read(sessionProvider.notifier).reset(), throwsA(isA<StateError>()));
    expect(c.read(sessionProvider), paired, reason: 'the old session stays until local teardown succeeds');
    expect(await store.load(), paired, reason: 'stored session and UI do not diverge');
    // The reset guard was released: a later session write is not blocked.
    await c.read(sessionProvider.notifier).set(paired);
    expect(c.read(sessionProvider), paired);
  });

  test('SEC-9/P2: eraseAndUnpair refuses to clear the session when wipe fails and releases the guard', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = _ThrowingWipeStore(db);
    const paired = Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: 'old', deviceName: 'Kitchen');
    await store.save(paired);
    final c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('dtest'),
      sessionStoreProvider.overrideWith((ref) => store),
      initialSessionProvider.overrideWithValue(paired),
      hubApiProvider.overrideWithValue(null),
      syncClientProvider.overrideWithValue(null),
      pictureStoreProvider.overrideWithValue(null),
    ]);
    addTearDown(c.dispose);

    await expectLater(c.read(sessionProvider.notifier).eraseAndUnpair(), throwsA(isA<StateError>()));
    expect(c.read(sessionProvider), paired);
    expect(await store.load(), paired);
    await c.read(sessionProvider.notifier).set(paired);
    expect(c.read(sessionProvider), paired);
  });

  test('SEC-9/P2: a throwing sync stop does not leak the reset guard or clear the session', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = SessionStore(db, secure: false);
    const paired = Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: 'old', deviceName: 'Kitchen');
    await store.save(paired);
    final sync = _ThrowingStopSync(db);
    addTearDown(sync.api.close);
    final c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('dtest'),
      sessionStoreProvider.overrideWith((ref) => store),
      initialSessionProvider.overrideWithValue(paired),
      hubApiProvider.overrideWithValue(null),
      syncClientProvider.overrideWithValue(null),
      activeSyncClientProvider.overrideWith((ref) => ActiveSyncClient()..client = sync),
      pictureStoreProvider.overrideWithValue(null),
    ]);
    addTearDown(c.dispose);

    await expectLater(c.read(sessionProvider.notifier).reset(), throwsA(isA<StateError>()));
    expect(c.read(sessionProvider), paired);
    expect(await store.load(), paired);
    await c.read(sessionProvider.notifier).set(paired);
    expect(c.read(sessionProvider), paired, reason: 'the reset guard was decremented even though stop threw');
  });

  test('SEC-9: pairedWith stops the live sync client before wiping and switching sessions', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = SessionStore(db, secure: false);
    await store.save(_paired('old'));
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await seed.upsert('notes', 'n1', {'body': 'old local copy'});
    final events = <String>[];
    final sync = _OrderSync(db, events);
    addTearDown(sync.api.close);
    final c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('dtest'),
      sessionStoreProvider.overrideWith((ref) => _OrderStore(db, events)),
      initialSessionProvider.overrideWithValue(_paired('old')),
      hubApiProvider.overrideWithValue(null),
      syncClientProvider.overrideWithValue(null),
      activeSyncClientProvider.overrideWith((ref) => ActiveSyncClient()..client = sync),
      pictureStoreProvider.overrideWithValue(null),
    ]);
    addTearDown(c.dispose);

    await c.read(sessionProvider.notifier).pairedWith(
          Uri.parse('http://new.hub:8080'),
          const PairResult(status: 'approved', token: 'new', deviceId: 'd2', role: DeviceRole.kitchen, admin: true),
          name: 'New display',
        );
    expect(events, ['stop', 'wipe'], reason: 'the old live client must stop before the local wipe and session switch');
    final s = c.read(sessionProvider);
    expect((s.mode, s.hubUrl, s.deviceId, s.token, s.admin, s.deviceName), (SessionMode.hub, 'http://new.hub:8080', 'd2', 'new', true, 'New display'));
    expect(c.read(sessionResettingProvider), isFalse);
    expect(await SyncStore(db).readRow('notes', 'n1'), isNull, reason: 'the old local copy is wiped');
  });

  testWidgets('SEC-9/P2: HubSection leave shows busy while teardown waits and surfaces a failed wipe without clearing the session', (tester) async {
    final handle = tester.ensureSemantics();
    final dir = Directory.systemTemp.createTempSync('dearth-solo-leave-');
    builtInHubDirOverride = '${dir.path}/hub';
    addTearDown(() {
      builtInHubDirOverride = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = _GatedThrowingWipeStore(db);
    const paired = Session(mode: SessionMode.solo, hubUrl: 'http://127.0.0.1:8787', deviceId: 'd1', token: 'tok', admin: true, deviceName: 'Kitchen');
    await tester.runAsync(() => store.save(paired));
    final now = AppHarness.defaultNow;
    final container = ProviderContainer(overrides: [
      envProvider.overrideWithValue(AppEnv(e2e: true, fakeNow: now)),
      dbProvider.overrideWithValue(db),
      sessionStoreProvider.overrideWith((ref) => store),
      initialSessionProvider.overrideWithValue(paired),
      nodeIdProvider.overrideWithValue('dtest'),
      actorProvider.overrideWith((ref) => ref.watch(grownUpActorProvider)),
      soundProvider.overrideWithValue(const SilentSound()),
      hubApiProvider.overrideWithValue(null),
      syncClientProvider.overrideWithValue(null),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const DearthApp()));
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    container.read(routerProvider).go('/settings/hub');
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(byId('hub.leave'), findsOneWidget);
    await tester.ensureVisible(byId('hub.leave'));
    await tester.tap(byId('hub.leave'));
    for (var i = 0; i < 10 && byId('dialog.confirm.ok').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(byId('dialog.confirm.ok'));
    for (var i = 0; i < 40 && !store.entered.isCompleted; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(store.entered.isCompleted, isTrue, reason: 'teardown reached the failing wipe');
    // The setState that shows progress was scheduled just before the wipe
    // gate; pump one frame before inspecting the widget tree.
    await tester.pump(const Duration(milliseconds: 50));
    expect(byId('hub.leave.progress'), findsOneWidget, reason: 'unbounded teardown shows busy progress');
    final leaveRow = tester.widgetList<DListRow>(find.byType(DListRow)).singleWhere((r) => r.id == 'hub.leave');
    expect(leaveRow.onTap, isNull, reason: 'leave cannot be started again while teardown is pending');
    expect(container.read(sessionProvider), paired);

    store.gate.complete();
    for (var i = 0; i < 40 && byId('hub.leave.error').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(byId('hub.leave.error'), findsOneWidget, reason: 'the failed wipe is surfaced inline');
    expect(find.textContaining('Couldn’t delete this household'), findsWidgets);
    expect(byId('hub.leave.progress'), findsNothing);
    expect(container.read(sessionProvider), paired, reason: 'the session stays until teardown succeeds');
    expect(await tester.runAsync(store.load), paired, reason: 'stored session matches the kept in-memory session');
    final toasts = container.read(toastProvider).items.map((t) => t.message).join('\n');
    expect(toasts, contains('Couldn’t delete this household'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    handle.dispose();
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets('SEC-9/P2: recovery erase surfaces a failed Solo Hub erase, keeps the session and offers retry', (tester) async {
    final handle = tester.ensureSemantics();
    final dir = Directory.systemTemp.createTempSync('dearth-solo-recovery-fail-');
    final hubDir = Directory('${dir.path}/hub')..createSync(recursive: true);
    File('${hubDir.path}/dearth.db').writeAsStringSync('solo data');
    File('${hubDir.path}/secret.key').writeAsStringSync('solo secret');
    builtInHubDirOverride = hubDir.path;
    addTearDown(() {
      if (hubDir.existsSync()) Process.runSync('chmod', ['700', hubDir.path]);
      builtInHubDirOverride = null;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    expect(Process.runSync('chmod', ['500', hubDir.path]).exitCode, 0);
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
      pictureStoreProvider.overrideWithValue(null),
    ]);
    await h.settle();
    expect(byId('screen.recover'), findsOneWidget);

    await tester.tap(byId('recover.erase'));
    await h.settle(5);
    await tester.tap(byId('dialog.confirm.ok'));
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
      if (byId('recover.erase.error').evaluate().isNotEmpty) break;
    }
    expect(byId('recover.erase.error'), findsOneWidget, reason: 'the failed Hub erase is surfaced on the recovery screen');
    expect(find.textContaining('Couldn’t erase this device'), findsWidgets);
    expect(byId('screen.recover'), findsOneWidget, reason: 'the user stays on recovery with a retry path');
    expect(byId('recover.retry'), findsOneWidget);
    expect(byId('recover.erase'), findsOneWidget);
    expect(hubDir.existsSync(), isTrue);
    expect(h.container.read(sessionProvider).mode, SessionMode.solo, reason: 'the session is kept until the erase succeeds');
    await h.shutdown();
    handle.dispose();
  }, skip: Platform.isWindows, timeout: const Timeout(Duration(seconds: 30)));
}
