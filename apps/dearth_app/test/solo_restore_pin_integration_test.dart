import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/solo/built_in_hub.dart';
import 'package:dearth_app/core/solo/solo_backup.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/core/sync/sync_client.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/app_harness.dart';

/// A store whose snapshot replacement can be held, so the pre-sync window
/// after a Solo Hub import can be observed deterministically.
class _GatedSyncStore extends SyncStore {
  _GatedSyncStore(super.db);
  bool arm = false;
  Completer<void>? entered;
  Completer<void>? gate;
  bool armPost = false;
  Completer<void>? postEntered;
  Completer<void>? postGate;

  @override
  Future<void> replaceAll(Map<String, List<Map<String, Object?>>> snapshot) async {
    if (arm && gate != null) {
      arm = false;
      if (entered != null && !entered!.isCompleted) entered!.complete();
      await gate!.future;
    }
    return super.replaceAll(snapshot);
  }

  @override
  Future<Hlc?> newestStamp() async {
    if (armPost && postGate != null) {
      armPost = false;
      if (postEntered != null && !postEntered!.isCompleted) postEntered!.complete();
      await postGate!.future;
    }
    return super.newestStamp();
  }
}

/// Real built-in Hub integration for OPS-9/SEC-1: restore -> sync barrier ->
/// fresh PIN -> Settings unlock, including stale placeholder and delayed sync.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dearth-solo-pin-int-');
    builtInHubDirOverride = p.join(tmp.path, 'hub');
    HttpOverrides.global = null;
  });

  tearDown(() async {
    try {
      await BuiltInHub.erase().timeout(const Duration(seconds: 3));
    } on Object {
      // A failed test may leave the Hub busy; do not hang the suite teardown.
    }
    builtInHubDirOverride = null;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<AppHarness> boot(WidgetTester tester, {List<Override> overrides = const []}) async {
    HttpOverrides.global = null;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pathChannel, (call) async => switch (call.method) {
          'getDownloadsDirectory' => tmp.path,
          'getApplicationDocumentsDirectory' => tmp.path,
          'getTemporaryDirectory' => tmp.path,
          _ => null,
        });
    addTearDown(() {
      messenger.setMockMethodCallHandler(pathChannel, null);
    });
    final h = await AppHarness.boot(tester, overrides: overrides);
    addTearDown(() {
      try {
        h.container.dispose();
      } on Object {
        // Already shut down by the test itself.
      }
    });
    return h;
  }

  /// Stops sync and the built-in Hub before disposing the widget container.
  /// The Hub stop future is created in tester.runAsync's real-async zone (but
  /// awaited only while pumping the fake zone), so the shared stop future
  /// stays awaitable by later widget tests after this test's FakeAsync zone is
  /// gone.
  Future<void> shutdownApp(WidgetTester tester, AppHarness h) async {
    final client = h.container.read(syncClientProvider);
    h.container.read(hubApiProvider)?.close();
    var clientDone = client == null;
    var hubDone = false;
    if (client != null) {
      unawaited(client.stop().whenComplete(() => clientDone = true));
    }
    late Future<void> eraseFuture;
    await tester.runAsync(() async {
      eraseFuture = BuiltInHub.erase();
    });
    unawaited(eraseFuture.whenComplete(() => hubDone = true));
    for (var i = 0; i < 400 && !(clientDone && hubDone); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(clientDone && hubDone, isTrue, reason: 'sync and the built-in Hub stop before the widget test ends');
    await h.shutdown();
  }

  Future<void> pumpUntil(WidgetTester tester, FutureOr<bool> Function() done, {int tries = 800, String? reason}) async {
    for (var i = 0; i < tries; i++) {
      final ok = await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 15));
        return await done();
      });
      if (ok == true) return;
      await tester.pump(const Duration(milliseconds: 30));
    }
    fail('Timed out waiting${reason == null ? '' : ' for $reason'}');
  }

  Future<List<Profile>> localProfiles(AppHarness h) => h.container.read(dbProvider).select(h.container.read(dbProvider).profiles).get();

  bool deleted(Object? v) => v == true || v == 1 || (v is num && v != 0);

  Future<void> startSolo(WidgetTester tester, AppHarness h, {required String family, required String grownUp, required String pin}) async {
    Object? startError;
    var started = false;
    unawaited(h.container.read(sessionProvider.notifier).startSolo(
          family: family,
          grownUp: grownUp,
          pin: pin,
          role: DeviceRole.kitchen,
          deviceName: 'Kitchen',
        ).then((_) => started = true, onError: (Object e, StackTrace _) {
          startError = e;
          started = true;
        }));
    await pumpUntil(
      tester,
      () {
        if (startError != null) fail('startSolo failed: $startError');
        if (!started) return false;
        final s = h.container.read(sessionProvider);
        if (!s.isSolo) return false;
        final profiles = h.container.read(profilesProvider).value;
        if (profiles == null || !profiles.any((p) => p.name == grownUp)) return false;
        final client = h.container.read(syncClientProvider);
        return client != null && client.state.phase == SyncPhase.live;
      },
      reason: 'Solo household $family to sync',
      tries: 400,
    );
  }

  Future<void> stopSync(WidgetTester tester, SyncClient client) async {
    unawaited(client.stop());
    await pumpUntil(tester, () => client.state.phase == SyncPhase.idle, reason: 'sync to stop');
  }

  Future<File> prepareBackupAndFreshSolo(WidgetTester tester, AppHarness h) async {
    final backupsDir = Directory(p.join(tmp.path, 'Dearth Backups'))..createSync(recursive: true);
    final backup = File(p.join(backupsDir.path, 'dearth-solo-backup-2026-12-27T12-00-00.jsonl'));
    backup.writeAsStringSync(
      '${jsonEncode({
            'format': kSoloBackupFormat,
            'version': kSoloBackupVersion,
            'export': {
              'schema': kSchemaMajor,
              'tables': {
                'households': [
                  {'id': Ids.household, 'name': 'The Parkers'},
                ],
                'profiles': [
                  {'id': 'sam', 'name': 'Sam', 'role': ProfileRole.adult, 'sort_key': 'a'},
                  {'id': 'ava', 'name': 'Ava', 'role': ProfileRole.child, 'sort_key': 'b'},
                ],
                'notes': [
                  {'id': 'n1', 'body': 'from the backup'},
                ],
              },
            },
          })}\n',
    );
    await startSolo(tester, h, family: 'Fresh Solo', grownUp: 'Placeholder', pin: '1111');
    final placeholders = await tester.runAsync(() => localProfiles(h));
    final placeholder = placeholders!.singleWhere((p) => p.name == 'Placeholder');
    expect(placeholder.pinHash, isNotNull);
    expect(verifyPin('1111', placeholder.pinHash!), isTrue);
    return backup;
  }

  Future<void> unlockWith(WidgetTester tester, AppHarness h, String pin) async {
    await pumpUntil(
      tester,
      () {
        final g = h.container.read(grownUpProvider);
        return g.policyLoaded && h.container.read(profilesProvider).hasValue;
      },
      reason: 'policy and profiles to load',
    );
    final ok = await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock(pin));
    expect(ok, isTrue, reason: 'the current adult PIN unlocks before restoring');
  }

  Future<void> enterPin(WidgetTester tester, AppHarness h, String pin) async {
    for (final d in pin.split('')) {
      await tester.tap(byId('pin.key.$d'));
      await h.settle(1);
    }
    await tester.tap(byId('pin.key.ok'));
    await h.settle(4);
  }

  Future<void> restoreFromHubUi(WidgetTester tester, AppHarness h, File backup) async {
    h.container.read(routerProvider).go('/settings/hub');
    await pumpUntil(tester, () => byId('hub.solo.restore').evaluate().isNotEmpty, reason: 'Hub restore row');
    await tester.ensureVisible(byId('hub.solo.restore'));
    await tester.tap(byId('hub.solo.restore'));
    await pumpUntil(tester, () => byId('hub.solo.restore.sheet').evaluate().isNotEmpty, reason: 'backup picker');
    await h.settle(4);
    final name = p.basename(backup.path);
    expect(byId('hub.solo.restore.$name'), findsOneWidget);
    await tester.tap(byId('hub.solo.restore.$name'));
    await pumpUntil(tester, () => byId('dialog.confirm.ok').evaluate().isNotEmpty, reason: 'restore confirm');
    await h.settle(4);
    await tester.tap(byId('dialog.confirm.ok'));
    await h.settle(2);
  }

  Future<void> waitHubPin(WidgetTester tester, AppHarness h, {required String adultName, required String pin}) async {
    final s = h.container.read(sessionProvider);
    final api = HubApi(Uri.parse(s.hubUrl!), token: s.token);
    try {
      await pumpUntil(
        tester,
        () async {
          final snap = await api.snapshot();
          final rows = ((snap['tables']! as Map<String, Object?>)['profiles']! as List).cast<Map<String, Object?>>();
          final sam = rows.where((r) => r['name'] == adultName).firstOrNull;
          final ok = sam != null && sam['pin_hash'] is String && verifyPin(pin, sam['pin_hash']! as String);
          return ok;
        },
        reason: 'Hub to receive the fresh PIN',
        tries: 120,
      );
      final r = await tester.runAsync(() => api.unlockGrownUp(pin));
      expect(r!.profileId, isNotEmpty);
    } finally {
      api.close();
    }
  }

  testWidgets('OPS-9/SEC-1: real Solo restore waits for sync, sets a fresh PIN on the restored adult, syncs to the Hub and opens Settings', (tester) async {
    final handle = tester.ensureSemantics();
    late _GatedSyncStore gated;
    final h = await boot(tester, overrides: [
      storeProvider.overrideWith((ref) {
        final s = _GatedSyncStore(ref.watch(dbProvider));
        gated = s;
        return s;
      }),
    ]);
    try {
      await h.settle(5);
      final backup = await prepareBackupAndFreshSolo(tester, h);
      await unlockWith(tester, h, '1111');
      // Freeze live socket ops so the gated snapshot replacement is the only
      // way the restored household can reach the local replica.
      final client = h.container.read(syncClientProvider)!;
      await stopSync(tester, client);

      // Hold the local snapshot replacement right after the Hub import commits:
      // the gate must not be armed or the reset panel shown until the replica
      // actually reflects the restored household.
      gated.arm = true;
      gated.entered = Completer<void>();
      gated.gate = Completer<void>();
      await restoreFromHubUi(tester, h, backup);
      await pumpUntil(tester, () => gated.entered!.isCompleted, reason: 'restore snapshot barrier');
      expect(h.container.read(grownUpProvider).pinResetRequired, isFalse, reason: 'reset is not armed before the local replica reflects the restore');
      expect(byId('settings.pinreset'), findsNothing, reason: 'reset panel stays closed during the pre-sync window');
      expect(byId('hub.solo.progress'), findsOneWidget, reason: 'restore progress stays visible while the replica catches up');
      expect(h.container.read(profilesProvider).value?.any((p) => p.name == 'Placeholder'), isTrue,
          reason: 'local replica is still the pre-restore placeholder while held');
      gated.gate!.complete();
      await pumpUntil(tester, () => h.container.read(grownUpProvider).pinResetRequired && byId('settings.pinreset').evaluate().isNotEmpty, reason: 'restored PIN-reset panel');
      expect(h.container.read(grownUpProvider).pinResetConfirmed, isTrue);
      expect(h.container.read(grownUpProvider).pinResetRequired, isTrue);
      expect(h.container.read(grownUpOpenProvider), isFalse);
      expect(byId('settings.pinreset.existingpin'), findsNothing, reason: 'a confirmed restore never offers the stale existing-PIN shortcut');
      expect(byId('settings.pinreset.pad'), findsOneWidget);
      final restored = await tester.runAsync(() => localProfiles(h));
      expect(restored!.any((p) => p.name == 'Sam'), isTrue);
      expect(restored.any((p) => p.name == 'Ava'), isTrue);
      expect(restored.any((p) => p.name == 'Placeholder' && !p.deleted), isFalse, reason: 'local replica reflects the restored household before the panel appears');
      expect(restored.firstWhere((p) => p.name == 'Sam').pinHash, isNull, reason: 'restored profiles have no PIN hash');

      await enterPin(tester, h, '2468');
      expect(byId('settings.pinreset'), findsOneWidget, reason: 'still confirming the chosen PIN');
      await enterPin(tester, h, '2468');
      await pumpUntil(tester, () => !h.container.read(grownUpProvider).pinResetRequired && byId('screen.settings').evaluate().isNotEmpty, reason: 'Settings to unlock after setting the PIN');
      expect(byId('settings.pinreset'), findsNothing);
      expect(h.container.read(grownUpOpenProvider), isTrue);
      expect(h.container.read(grownUpProvider).proof, isNull, reason: 'admin unlock did not wait for a Hub proof');
      expect(h.container.read(grownUpProvider).failures, 0, reason: 'the new PIN was never recorded as a failure');
      expect(h.container.read(grownUpProvider).lockedUntilMs, 0);
      final after = await tester.runAsync(() => localProfiles(h));
      final sam = after!.firstWhere((p) => p.name == 'Sam');
      expect(verifyPin('2468', sam.pinHash!), isTrue, reason: 'the fresh PIN landed on the restored adult');
      expect(after.any((p) => p.name == 'Placeholder' && !p.deleted), isFalse);

      client.start();
      await pumpUntil(tester, () => client.state.phase == SyncPhase.live, reason: 'sync live after restart', tries: 80);
      await waitHubPin(tester, h, adultName: 'Sam', pin: '2468');
      final s = h.container.read(sessionProvider);
      final api = HubApi(Uri.parse(s.hubUrl!), token: s.token);
      try {
        final snap = await tester.runAsync(api.snapshot);
        final rows = ((snap!['tables']! as Map<String, Object?>)['profiles']! as List).cast<Map<String, Object?>>();
        final hubSam = rows.singleWhere((r) => r['name'] == 'Sam');
        expect(verifyPin('2468', hubSam['pin_hash']! as String), isTrue);
        expect(rows.any((r) => r['name'] == 'Placeholder' && !deleted(r['deleted'])), isFalse);
      } finally {
        api.close();
      }
    } finally {
      await shutdownApp(tester, h);
      handle.dispose();
    }
  }, timeout: const Timeout(Duration(seconds: 120)));

  testWidgets('OPS-9/SEC-1: delayed sync — after restore the new PIN unlocks Settings locally as admin and still reaches the Hub', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await boot(tester);
    HubApi? api;
    try {
      await h.settle(5);
      final backup = await prepareBackupAndFreshSolo(tester, h);
      await unlockWith(tester, h, '1111');
      await restoreFromHubUi(tester, h, backup);
      await pumpUntil(tester, () => h.container.read(grownUpProvider).pinResetRequired && byId('settings.pinreset').evaluate().isNotEmpty, reason: 'restored PIN-reset panel');
      expect(h.container.read(grownUpProvider).pinResetConfirmed, isTrue);

      // Freeze the outbox push: the pin_hash op cannot reach the Hub before the
      // auto-unlock. A Hub proof round trip would 403; the admin path must open.
      final client = h.container.read(syncClientProvider)!;
      await stopSync(tester, client);

      await enterPin(tester, h, '2468');
      await enterPin(tester, h, '2468');
      await pumpUntil(tester, () => !h.container.read(grownUpProvider).pinResetRequired && byId('screen.settings').evaluate().isNotEmpty, reason: 'Settings to unlock while sync is stopped');
      expect(byId('screen.settings'), findsOneWidget);
      expect(h.container.read(grownUpOpenProvider), isTrue);
      expect(h.container.read(grownUpProvider).failures, 0, reason: 'no spurious 403/wrong-PIN failure while the outbox is still pending');
      expect(h.container.read(grownUpProvider).lockedUntilMs, 0);
      final s = h.container.read(sessionProvider);
      api = HubApi(Uri.parse(s.hubUrl!), token: s.token);
      final beforePush = await tester.runAsync(api.snapshot);
      final beforeRows = ((beforePush!['tables']! as Map<String, Object?>)['profiles']! as List).cast<Map<String, Object?>>();
      final beforeSam = beforeRows.singleWhere((r) => r['name'] == 'Sam');
      expect(beforeSam['pin_hash'], isNull, reason: 'sync is still stopped, so the Hub has not received the new PIN yet');

      // Reconnecting pushes the queued PIN hash and the Hub verifies it.
      client.start();
      await pumpUntil(tester, () => client.state.phase == SyncPhase.live, reason: 'sync live after restart', tries: 80);
      await waitHubPin(tester, h, adultName: 'Sam', pin: '2468');
    } finally {
      api?.close();
      await shutdownApp(tester, h);
      handle.dispose();
    }
  }, timeout: const Timeout(Duration(seconds: 120)));

  testWidgets('OPS-9/SEC-1: pre-sync stale placeholder cannot receive the new PIN or trigger the existing-PIN shortcut', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await boot(tester);
    HubApi? api;
    try {
      await h.settle(5);
      final backup = await prepareBackupAndFreshSolo(tester, h);

      // Freeze local sync, then import the restored household on the Hub while
      // this device still holds the fresh Solo placeholder with its old PIN.
      final client = h.container.read(syncClientProvider)!;
      await stopSync(tester, client);
      final s = h.container.read(sessionProvider);
      api = HubApi(Uri.parse(s.hubUrl!), token: s.token);
      await tester.runAsync(() async {
        await importSoloBackup(api!, backup, onBeforeImport: () async {
          await h.db.kvSet('grownup.pinResetRequired', '1');
        });
      });
      final stale = await tester.runAsync(() => localProfiles(h));
      final placeholder = stale!.singleWhere((p) => p.name == 'Placeholder');
      expect(verifyPin('1111', placeholder.pinHash!), isTrue, reason: 'local replica is still the stale placeholder');
      expect(stale.any((p) => p.name == 'Sam'), isFalse);

      await tester.runAsync(() => h.container.read(grownUpProvider.notifier).requirePinReset(restoreConfirmed: true));
      h.container.read(routerProvider).go('/settings');
      await pumpUntil(tester, () => byId('settings.pinreset').evaluate().isNotEmpty, reason: 'PIN-reset panel');
      expect(byId('settings.pinreset.existingpin'), findsNothing, reason: 'stale placeholder PIN is never offered for a confirmed restore');
      expect(byId('settings.pinreset.pad'), findsOneWidget);
      expect(h.container.read(grownUpOpenProvider), isFalse);

      await enterPin(tester, h, '2468');
      await enterPin(tester, h, '2468');
      await pumpUntil(tester, () => !h.container.read(grownUpProvider).pinResetRequired && byId('screen.settings').evaluate().isNotEmpty, reason: 'Settings to unlock after the verified PIN write');
      final after = await tester.runAsync(() => localProfiles(h));
      final sam = after!.singleWhere((p) => p.name == 'Sam');
      expect(verifyPin('2468', sam.pinHash!), isTrue, reason: 'the new PIN is written to the authoritative restored adult, not the placeholder');
      final oldPlaceholder = after.where((p) => p.name == 'Placeholder').toList();
      expect(oldPlaceholder.where((p) => !p.deleted && p.pinHash != null && verifyPin('2468', p.pinHash!)), isEmpty, reason: 'the doomed placeholder never receives the new PIN');
      expect(oldPlaceholder.every((p) => p.deleted), isTrue, reason: 'the refresh removed the placeholder from the local replica');
      expect(h.container.read(grownUpProvider).failures, 0);

      // The Hub still has no PIN until sync reconnects and pushes the outbox.
      final beforePush = await tester.runAsync(api.snapshot);
      final beforeRows = ((beforePush!['tables']! as Map<String, Object?>)['profiles']! as List).cast<Map<String, Object?>>();
      expect(beforeRows.singleWhere((r) => r['name'] == 'Sam')['pin_hash'], isNull);
      client.start();
      await pumpUntil(tester, () => client.state.phase == SyncPhase.live, reason: 'sync live after restart', tries: 80);
      await waitHubPin(tester, h, adultName: 'Sam', pin: '2468');
    } finally {
      api?.close();
      await shutdownApp(tester, h);
      handle.dispose();
    }
  }, timeout: const Timeout(Duration(seconds: 120)));

  testWidgets('OPS-9/SEC-1: same-Hub restore clears the old PIN hash and setNewPinAfterRestore succeeds', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await boot(tester);
    HubApi? api;
    try {
      await h.settle(5);
      await startSolo(tester, h, family: 'The Parkers', grownUp: 'Sam', pin: '2468');
      await unlockWith(tester, h, '2468');
      final backupsDir = Directory(p.join(tmp.path, 'Dearth Backups'))..createSync(recursive: true);
      final s = h.container.read(sessionProvider);
      api = HubApi(Uri.parse(s.hubUrl!), token: s.token);
      final backup = await tester.runAsync(() => exportSoloBackup(api!, now: DateTime.utc(2026, 12, 27, 12), directory: backupsDir));
      expect(backup!.readAsStringSync(), isNot(contains('pin_hash')));

      await restoreFromHubUi(tester, h, backup);
      await pumpUntil(tester, () => h.container.read(grownUpProvider).pinResetRequired && byId('settings.pinreset').evaluate().isNotEmpty, reason: 'restored PIN-reset panel');
      expect(h.container.read(grownUpProvider).pinResetConfirmed, isTrue);
      expect(byId('settings.pinreset.existingpin'), findsNothing, reason: 'same-Hub restore never offers the old PIN');
      expect(byId('settings.pinreset.pad'), findsOneWidget);
      final restoredLocal = await tester.runAsync(() => localProfiles(h));
      expect(restoredLocal!.singleWhere((p) => p.name == 'Sam').pinHash, isNull, reason: 'restore clears the old PIN hash (kernel emits pin_hash null)');

      await enterPin(tester, h, '1357');
      await enterPin(tester, h, '1357');
      await pumpUntil(tester, () => !h.container.read(grownUpProvider).pinResetRequired && byId('screen.settings').evaluate().isNotEmpty, reason: 'fresh PIN to replace the restored old PIN');
      final after = await tester.runAsync(() => localProfiles(h));
      expect(verifyPin('1357', after!.singleWhere((p) => p.name == 'Sam').pinHash!), isTrue);
      await waitHubPin(tester, h, adultName: 'Sam', pin: '1357');
    } finally {
      api?.close();
      await shutdownApp(tester, h);
      handle.dispose();
    }
  }, timeout: const Timeout(Duration(seconds: 120)));

  testWidgets('OPS-9/SEC-1: the in-memory restore latch keeps every gate closed after the snapshot replaces profiles and before the reset flag is armed', (tester) async {
    final handle = tester.ensureSemantics();
    late _GatedSyncStore gated;
    final h = await boot(tester, overrides: [
      storeProvider.overrideWith((ref) {
        final s = _GatedSyncStore(ref.watch(dbProvider));
        gated = s;
        return s;
      }),
    ]);
    try {
      await h.settle(5);
      final backup = await prepareBackupAndFreshSolo(tester, h);
      await unlockWith(tester, h, '1111');
      final client = h.container.read(syncClientProvider)!;
      await stopSync(tester, client);

      gated.armPost = true;
      gated.postEntered = Completer<void>();
      gated.postGate = Completer<void>();
      await restoreFromHubUi(tester, h, backup);
      await pumpUntil(tester, () => gated.postEntered!.isCompleted, reason: 'restore snapshot committed');
      final restored = await tester.runAsync(() => localProfiles(h));
      expect(restored!.any((p) => p.name == 'Sam' && p.pinHash == null), isTrue, reason: 'the PIN-less restored household is already in the replica');
      await pumpUntil(
        tester,
        () => h.container.read(profilesProvider).value?.any((p) => p.name == 'Sam') == true,
        reason: 'profiles stream reflects the restored household',
      );
      final g = h.container.read(grownUpProvider);
      expect(g.restoreInProgress, isTrue);
      expect(g.pinResetRequired, isFalse, reason: 'the reset panel stays hidden until the sync barrier completes');
      expect(h.container.read(grownUpOpenProvider), isFalse, reason: 'no fail-open window after the snapshot commit');
      expect(h.container.read(grownUpUnlockedProvider), isFalse);
      expect(h.container.read(grownUpActorProvider), isNull);
      expect(h.container.read(grownUpProvider.notifier).isOpen, isFalse);
      expect(byId('settings.pinreset'), findsNothing);

      gated.postGate!.complete();
      await pumpUntil(tester, () => h.container.read(grownUpProvider).pinResetRequired && byId('settings.pinreset').evaluate().isNotEmpty, reason: 'restored PIN-reset panel after the barrier');
      expect(h.container.read(grownUpProvider).pinResetConfirmed, isTrue);
      expect(h.container.read(grownUpProvider).restoreInProgress, isFalse);
      expect(h.container.read(grownUpOpenProvider), isFalse);
      await enterPin(tester, h, '2468');
      await enterPin(tester, h, '2468');
      await pumpUntil(tester, () => !h.container.read(grownUpProvider).pinResetRequired && byId('screen.settings').evaluate().isNotEmpty, reason: 'Settings to unlock after setting the PIN');
    } finally {
      await shutdownApp(tester, h);
      handle.dispose();
    }
  }, timeout: const Timeout(Duration(seconds: 120)));
}
