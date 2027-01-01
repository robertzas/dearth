import 'dart:async';

import 'package:dearth_app/core/pictures/picture_store.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _SlowVault implements TokenVault {
  final entries = <String, String>{};
  Completer<void>? writeStarted;
  Completer<void>? writeGate;

  @override
  Future<String?> read(String key) async => entries[key];

  @override
  Future<void> write(String key, String value) async {
    final started = writeStarted;
    if (started != null && !started.isCompleted) started.complete();
    final gate = writeGate;
    if (gate != null) await gate.future;
    entries[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    entries.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('SEC-9/P2: a slow Welcome identity save is superseded by reset and cannot resurrect the token', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final vault = _SlowVault();
    final store = SessionStore(db, secure: true, vault: vault);
    const initial = Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: 'old', role: DeviceRole.kidRoom, deviceName: 'Kitchen');
    await store.save(initial);
    final c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('dtest'),
      sessionStoreProvider.overrideWith((ref) => store),
      initialSessionProvider.overrideWithValue(initial),
      hubApiProvider.overrideWithValue(null),
      syncClientProvider.overrideWithValue(null),
      pictureStoreProvider.overrideWithValue(null),
    ]);
    addTearDown(c.dispose);

    vault.writeStarted = Completer<void>();
    vault.writeGate = Completer<void>();
    final saving = c.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd1', role: DeviceRole.kitchen, admin: true);
    await vault.writeStarted!.future.timeout(const Duration(seconds: 2));
    expect(c.read(sessionProvider).role, DeviceRole.kitchen, reason: 'in-memory ACL updated immediately');

    // Reset while the old Welcome save is still in the keystore write.
    final resetting = c.read(sessionProvider.notifier).reset();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    vault.writeGate!.complete();
    await saving;
    await resetting;

    expect(c.read(sessionProvider), const Session());
    expect(await store.load(), const Session(), reason: 'stored metadata stays empty');
    expect(vault.entries, isEmpty, reason: 'the old device token was not resurrected');
  });

  test('SEC-9/P2: a slow Welcome identity save is superseded by eraseAndUnpair and cannot resurrect the token', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final vault = _SlowVault();
    final store = SessionStore(db, secure: true, vault: vault);
    const initial = Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: 'old', deviceName: 'Kitchen');
    await store.save(initial);
    vault.writeStarted = Completer<void>();
    vault.writeGate = Completer<void>();
    final c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('dtest'),
      sessionStoreProvider.overrideWith((ref) => store),
      initialSessionProvider.overrideWithValue(initial),
      hubApiProvider.overrideWithValue(null),
      syncClientProvider.overrideWithValue(null),
      pictureStoreProvider.overrideWithValue(null),
    ]);
    addTearDown(c.dispose);

    final saving = c.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd1', role: DeviceRole.personal, admin: true);
    await vault.writeStarted!.future.timeout(const Duration(seconds: 2));
    final erasing = c.read(sessionProvider.notifier).eraseAndUnpair();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    vault.writeGate!.complete();
    await saving;
    await erasing;

    expect(c.read(sessionProvider), const Session());
    expect(await store.load(), const Session());
    expect(vault.entries, isEmpty);
  });

  test('SEC-9/P2: a Welcome identity arriving during unlink is ignored and the stored session stays empty', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final vault = _SlowVault();
    final store = SessionStore(db, secure: true, vault: vault);
    const initial = Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: 'old', deviceName: 'Kitchen');
    await store.save(initial);
    vault.writeStarted = Completer<void>();
    vault.writeGate = Completer<void>();
    final c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('dtest'),
      sessionStoreProvider.overrideWith((ref) => store),
      initialSessionProvider.overrideWithValue(initial),
      hubApiProvider.overrideWithValue(null),
      syncClientProvider.overrideWithValue(null),
      pictureStoreProvider.overrideWithValue(null),
    ]);
    addTearDown(c.dispose);

    final saving = c.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd1', role: DeviceRole.personal, admin: false);    await vault.writeStarted!.future.timeout(const Duration(seconds: 2));
    final resetting = c.read(sessionProvider.notifier).reset();
    // A late Welcome frame for the old session while reset is in progress.
    await c.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd1', role: DeviceRole.kidRoom, admin: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    vault.writeGate!.complete();
    await saving;
    await resetting;

    expect(c.read(sessionProvider), const Session());
    expect(await store.load(), const Session());
    expect(vault.entries, isEmpty);
  });
}
