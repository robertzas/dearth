import 'dart:async';

import 'package:dearth_app/app/app.dart';
import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/env.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/sound.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

/// Blocks the persisted grown-up policy read until the test releases it.
class _GatedPolicyKv extends QueryInterceptor {
  final gate = Completer<void>();

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    if (statement.contains('kv_entries') && args.contains('grownup.pinResetRequired')) await gate.future;
    return super.runSelect(executor, statement, args);
  }
}

/// Fails the persisted grown-up policy read like unreadable local storage.
class _FailingPolicyKv extends QueryInterceptor {
  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) {
    if (statement.contains('kv_entries') && args.contains('grownup.pinResetRequired')) {
      return Future.error(StateError('kv storage unavailable'));
    }
    return super.runSelect(executor, statement, args);
  }
}

Future<void> _seedDisplayWithAdultPin(DearthDb db) async {
  final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
  await seed.commit([
    seed.makeOp('profiles', 'p-mom', {
      'name': 'Mom',
      'role': ProfileRole.adult,
      'color': 0,
      'emoji': '👩',
      'sort_key': 'a',
      'pin_hash': hashPin('2468', iterations: 1),
    }),
    seed.makeOp('devices', 'd-display', {'name': 'Display', 'role': DeviceRole.kitchen}),
  ]);
}

/// The app on a caller-supplied database, for storage failure/delay tests.
class _TestApp {
  _TestApp(this.tester, this.container);
  final WidgetTester tester;
  final ProviderContainer container;

  Future<void> settle([int frames = 20]) async {
    for (var i = 0; i < frames; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> shutdown() async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(const Duration(seconds: 1));
  }
}

Future<_TestApp> _bootWithDb(WidgetTester tester, DearthDb db) async {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  ensureTimeZones();
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(overrides: [
    envProvider.overrideWithValue(AppEnv(e2e: true, fakeNow: AppHarness.defaultNow)),
    dbProvider.overrideWithValue(db),
    sessionStoreProvider.overrideWith((ref) => SessionStore(db, secure: false)),
    initialSessionProvider.overrideWithValue(
      const Session(mode: SessionMode.hub, hubUrl: 'http://hub.test', deviceId: 'd-display', token: 't', deviceName: 'Display'),
    ),
    nodeIdProvider.overrideWithValue('dtest'),
    actorProvider.overrideWith((ref) => ref.watch(grownUpActorProvider)),
    soundProvider.overrideWithValue(const SilentSound()),
    hubApiProvider.overrideWithValue(null),
    syncClientProvider.overrideWithValue(null),
  ]);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const DearthApp()));
  return _TestApp(tester, container);
}

/// OPS-5 / Solo restore: the restored household has no adult PIN, so Settings
/// first asks for a new 4–6 digit PIN (confirmed) and then unlocks normally.
void main() {
  Future<void> enterPin(WidgetTester tester, AppHarness h, String digits) async {
    for (final d in digits.split('')) {
      await tester.tap(byId('pin.key.$d'));
      await h.settle(1);
    }
    await tester.tap(byId('pin.key.ok'));
    await h.settle(6);
  }

  testWidgets('OPS-5: a restored household sets and confirms a new grown-up PIN before Settings opens', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await tester.runAsync(() => h.container.read(grownUpProvider.notifier).requirePinReset());
    await h.settle(4);
    h.container.read(routerProvider).go('/settings');
    await h.settle();
    expect(byId('settings.pinreset'), findsOneWidget);
    expect(byId('settings.pinreset.pad'), findsOneWidget);
    expect(find.textContaining('restored backup has no grown-up PIN'), findsOneWidget);

    await enterPin(tester, h, '2468');
    expect(byId('settings.pinreset'), findsOneWidget, reason: 'still confirming the chosen PIN');
    expect(find.text('Enter it again'), findsOneWidget);
    await enterPin(tester, h, '2468');
    await h.settle(30);

    expect(h.container.read(grownUpProvider).pinResetRequired, isFalse);
    expect(byId('settings.pinreset'), findsNothing);
    expect(byId('screen.settings'), findsOneWidget, reason: 'unlocked normal Settings after setting the PIN');
    expect(h.container.read(grownUpOpenProvider), isTrue);
    final people = (await tester.runAsync(() => h.db.select(h.db.profiles).get()))!;
    final mom = people.singleWhere((p) => p.id == 'p-mom');
    expect(verifyPin('2468', mom.pinHash!), isTrue);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-5: a mismatched confirmation stays on the setup panel with the flag set', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await tester.runAsync(() => h.container.read(grownUpProvider.notifier).requirePinReset());
    await h.settle(4);
    h.container.read(routerProvider).go('/settings');
    await h.settle();
    await enterPin(tester, h, '1234');
    expect(find.text('Enter it again'), findsOneWidget);
    await enterPin(tester, h, '4321');
    expect(byId('settings.pinreset'), findsOneWidget);
    expect(find.text('Choose a 4–6 digit PIN'), findsOneWidget);
    expect(h.container.read(grownUpProvider).pinResetRequired, isTrue);
    await enterPin(tester, h, '1234');
    await enterPin(tester, h, '1234');
    await h.settle(30);
    expect(h.container.read(grownUpProvider).pinResetRequired, isFalse);
    expect(byId('screen.settings'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-5: opening Settings while policy is still loading shows the locked gate, never a PIN reset pad', (tester) async {
    final handle = tester.ensureSemantics();
    final kv = _GatedPolicyKv();
    final db = DearthDb(NativeDatabase.memory().interceptWith(kv));
    addTearDown(db.close);
    await tester.runAsync(() => _seedDisplayWithAdultPin(db));
    final h = await _bootWithDb(tester, db);
    final router = h.container.read(routerProvider);
    router.go('/settings');
    await tester.pump();
    await tester.pump();
    expect(h.container.read(grownUpProvider).policyLoaded, isFalse);
    expect(byId('settings.pinreset'), findsNothing, reason: 'policy is still loading, not a confirmed restore');
    expect(byId('screen.settings.locked'), findsOneWidget);
    expect(byId('settings.pinreset.pad'), findsNothing);

    kv.gate.complete();
    await h.settle();
    expect(h.container.read(grownUpProvider).policyLoaded, isTrue);
    expect(h.container.read(grownUpProvider).pinResetRequired, isFalse);
    expect(byId('settings.pinreset'), findsNothing, reason: 'normal household with an existing PIN stays locked');
    expect(byId('screen.settings.locked'), findsOneWidget);
    final mom = (await tester.runAsync(() => (db.select(db.profiles)..where((p) => p.id.equals('p-mom'))).getSingle()))!;
    expect(mom.pinHash, isNotNull, reason: 'existing PIN was not overwritten');
    expect(verifyPin('2468', mom.pinHash!), isTrue);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-5: an unreadable policy store shows the locked gate, never a PIN reset pad', (tester) async {
    final handle = tester.ensureSemantics();
    final db = DearthDb(NativeDatabase.memory().interceptWith(_FailingPolicyKv()));
    addTearDown(db.close);
    await tester.runAsync(() => _seedDisplayWithAdultPin(db));
    final h = await _bootWithDb(tester, db);
    h.container.read(routerProvider).go('/settings');
    await h.settle();
    expect(h.container.read(grownUpProvider).pinResetRequired, isFalse);
    expect(byId('settings.pinreset'), findsNothing);
    expect(byId('settings.pinreset.pad'), findsNothing);
    expect(byId('screen.settings.locked'), findsOneWidget);
    final mom = (await tester.runAsync(() => (db.select(db.profiles)..where((p) => p.id.equals('p-mom'))).getSingle()))!;
    expect(verifyPin('2468', mom.pinHash!), isTrue);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-5: a stray reset flag with an existing adult PIN refuses to overwrite it and returns to the locked gate', (tester) async {
    final handle = tester.ensureSemantics();
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() async {
      await _seedDisplayWithAdultPin(db);
      await db.kvSet('grownup.pinResetRequired', '1');
    });
    final h = await _bootWithDb(tester, db);
    h.container.read(routerProvider).go('/settings');
    await h.settle();
    expect(byId('settings.pinreset'), findsOneWidget);
    expect(byId('settings.pinreset.existingpin'), findsOneWidget);
    expect(byId('settings.pinreset.pad'), findsNothing, reason: 'never offers a pad that could overwrite an existing PIN');
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).setNewPinAfterRestore('1357')), isFalse);
    final mom = (await tester.runAsync(() => (db.select(db.profiles)..where((p) => p.id.equals('p-mom'))).getSingle()))!;
    expect(verifyPin('2468', mom.pinHash!), isTrue);
    expect(verifyPin('1357', mom.pinHash!), isFalse);
    await tester.tap(byId('settings.pinreset.useExisting'));
    await h.settle();
    expect(byId('settings.pinreset'), findsNothing);
    expect(byId('screen.settings.locked'), findsOneWidget);
    expect(h.container.read(grownUpProvider).pinResetRequired, isFalse);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-5: a child-only restore explains there is no grown-up and lets one be added to finish setup', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await h.write((w) => [
          w.op('profiles', 'p-mom', {'archived': true}),
          w.op('profiles', 'p-dad', {'archived': true}),
        ]);
    await h.settle();
    await tester.runAsync(() => h.container.read(grownUpProvider.notifier).requirePinReset());
    await h.settle(4);
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).setNewPinAfterRestore('2468')), isFalse);
    expect(h.container.read(grownUpProvider).pinResetRequired, isTrue);
    h.container.read(routerProvider).go('/settings');
    await h.settle();
    expect(byId('settings.pinreset'), findsOneWidget);
    expect(byId('settings.pinreset.noadult'), findsOneWidget);
    expect(find.textContaining('This restored backup has no grown-up profile'), findsOneWidget);
    expect(find.textContaining('has no grown-up PIN'), findsNothing, reason: 'does not blame the PIN when nobody can hold it');
    await tester.enterText(find.descendant(of: byId('settings.pinreset.name'), matching: find.byType(EditableText)), 'Alex');
    await h.settle(2);
    await enterPin(tester, h, '2468');
    expect(find.text('Enter it again'), findsOneWidget);
    await enterPin(tester, h, '2468');
    await h.settle(60);
    expect(h.container.read(grownUpProvider).pinResetRequired, isFalse);
    expect(byId('settings.pinreset'), findsNothing);
    expect(byId('screen.settings'), findsOneWidget);
    final people = (await tester.runAsync(() => h.db.select(h.db.profiles).get()))!;
    final alex = people.singleWhere((p) => p.name == 'Alex');
    expect(alex.role, ProfileRole.adult);
    expect(verifyPin('2468', alex.pinHash!), isTrue);
    await h.shutdown();
    handle.dispose();
  });
}
