import 'package:dearth_app/core/device_start.dart';
import 'package:dearth_app/core/env.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/main.dart' show openDearth;
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

class _Vault implements TokenVault {
  final entries = <String, String>{};
  bool failingRead = false;

  @override
  Future<String?> read(String key) async {
    if (failingRead) throw StateError('keystore unavailable');
    return entries[key];
  }

  @override
  Future<void> write(String key, String value) async {
    entries[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    entries.remove(key);
  }
}

const _paired = Session(
  mode: SessionMode.hub,
  hubUrl: 'http://hub.lan:8080',
  deviceId: 'd1',
  deviceName: 'Kitchen',
  storageIssue: SessionStorageIssue.unreadable,
);

Future<void> _seed(DearthDb db, {String? token}) async {
  await db.kvSet('session.mode', SessionMode.hub.name);
  await db.kvSet('session.hub', 'http://hub.lan:8080');
  await db.kvSet('session.device', 'd1');
  await db.kvSet('session.admin', 'false');
  await db.kvSet('session.name', 'Kitchen');
  if (token != null) await db.kvSet('session.token', token);
  await db.into(db.outbox).insert(OutboxCompanion.insert(opId: 'waiting', opJson: '{}', createdMs: 0));
}

void main() {
  test('SEC-9: forceDemo does not wipe a paired display whose keystore token is missing or unreadable', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    await db.kvSet('session.mode', SessionMode.hub.name);
    await db.kvSet('session.hub', 'http://hub.lan:8080');
    await db.kvSet('session.device', 'd1');
    await db.kvSet('session.admin', 'false');
    await db.kvSet('session.name', 'Kitchen');
    await db.kvSet('onboarding.marker', 'keep');
    final container = await openDearth(openDb: () => db, env: const AppEnv(forceDemo: true));
    addTearDown(container.dispose);
    final s = container.read(sessionProvider);
    expect(s.mode, SessionMode.hub);
    expect(s.storageIssue, isNotNull, reason: 'the token could not be recovered (keystore failure or missing)');
    expect(s.isReady, isFalse);
    expect(s.isFresh, isFalse);
    expect(await db.kvGet('onboarding.marker'), 'keep', reason: 'forceDemo must not wipe a paired display awaiting recovery');
    expect(await db.kvGet('demo.seeded'), isNull, reason: 'no demo household was seeded over the paired replica');
  });

  test('SEC-9: forceDemo still seeds the demo on a genuinely fresh device', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final container = await openDearth(openDb: () => db, env: const AppEnv(forceDemo: true));
    addTearDown(container.dispose);
    final s = container.read(sessionProvider);
    expect(s.mode, SessionMode.demo);
    expect(s.isReady, isTrue);
    expect(await db.kvGet('demo.seeded'), isNotNull);
  });

  test('SEC-9: isFresh is true only for an unconfigured session without a storage failure', () {
    expect(const Session().isFresh, isTrue);
    expect(const Session(mode: SessionMode.demo).isFresh, isFalse);
    expect(
      const Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', storageIssue: SessionStorageIssue.unreadable).isFresh,
      isFalse,
    );
    expect(
      const Session(mode: SessionMode.solo, hubUrl: 'http://127.0.0.1:1', storageIssue: SessionStorageIssue.missingToken).isFresh,
      isFalse,
    );
  });

  test('SEC-9: startup reports an unreadable keystore without touching the outbox', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final vault = _Vault()..failingRead = true;
    final store = SessionStore(db, secure: true, vault: vault);
    await _seed(db, token: 'legacy');

    final start = await DeviceStart.read(db, store);
    expect(start.session.token, isNull);
    expect(start.session.storageIssue, SessionStorageIssue.unreadable);
    expect(start.session.isReady, isFalse);
    expect(await db.select(db.outbox).get(), hasLength(1), reason: 'load never wipes local data');
  });

  testWidgets('SEC-9: recovery screen retries without wiping and wipes only after explicit confirmation', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.boot(tester, overrides: [
      initialSessionProvider.overrideWithValue(_paired),
      syncClientProvider.overrideWithValue(null),
    ]);
    await h.settle();

    expect(byId('screen.recover'), findsOneWidget);
    expect(byId('screen.onboarding'), findsNothing, reason: 'keystore failure is not first run');
    // No token recoverable yet: retry must stay on recovery.
    await tester.runAsync(() => _seed(h.db));

    // Retry while storage still fails: stay on recovery, keep local outbox.
    await tester.tap(byId('recover.retry'));
    await h.settle(10);
    expect(byId('screen.recover'), findsOneWidget);
    expect(await h.db.select(h.db.outbox).get(), hasLength(1), reason: 'retry must not wipe');

    // Cancel the destructive dialog: still nothing lost.
    await tester.tap(byId('recover.erase'));
    await h.settle(5);
    expect(byId('dialog.confirm'), findsOneWidget);
    await tester.tap(byId('dialog.cancel'));
    await h.settle(5);
    expect(await h.db.select(h.db.outbox).get(), hasLength(1));

    // Confirm: now wipe and land on onboarding.
    await tester.tap(byId('recover.erase'));
    await h.settle(5);
    await tester.tap(byId('dialog.confirm.ok'));
    await h.settle();
    expect(h.container.read(sessionProvider).isReady, isFalse);
    expect(h.container.read(sessionProvider).storageIssue, isNull);
    expect(byId('screen.onboarding'), findsOneWidget);
    expect(await h.db.select(h.db.outbox).get(), isEmpty);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SEC-9: a successful retry recovers the paired session without losing data', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.boot(tester, overrides: [
      initialSessionProvider.overrideWithValue(_paired),
      syncClientProvider.overrideWithValue(null),
    ]);
    await h.settle();
    expect(byId('screen.recover'), findsOneWidget);
    await tester.runAsync(() => _seed(h.db, token: 'legacy'));

    await tester.tap(byId('recover.retry'));
    await h.settle();
    final s = h.container.read(sessionProvider);
    expect(s.isHub, isTrue);
    expect(s.token, 'legacy');
    expect(s.storageIssue, isNull);
    expect(byId('screen.recover'), findsNothing);
    expect(byId('screen.onboarding'), findsNothing);
    expect(await h.db.select(h.db.outbox).get(), hasLength(1), reason: 'recovered local changes still wait for sync');
    await h.shutdown();
    handle.dispose();
  });
}
