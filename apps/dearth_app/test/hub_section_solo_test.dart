import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/solo/solo_backup.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/core/sync/sync_client.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'support/app_harness.dart';

class _StaticSyncClient extends SyncClient {
  _StaticSyncClient(DearthDb db, {required this.refreshOk})
      : super(
          db: db,
          store: SyncStore(db),
          clock: HlcClock('sync'),
          api: HubApi(Uri.parse('http://solo.test'), token: 't'),
          token: 't',
          appVersion: 'test',
          platform: 'test',
        );
  final bool refreshOk;

  @override
  Future<bool> refreshFromHub({Duration timeout = const Duration(seconds: 15)}) async => refreshOk;
}

/// HubSection's Solo backup/restore busy state, single-flight guard and
/// post-restore grown-up PIN reset (OPS-9, SEC-1/SEC-6).
void main() {
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');

  Session soloSession() => const Session(
        mode: SessionMode.solo,
        hubUrl: 'http://solo.test',
        deviceId: 'dev-1',
        token: 't',
        admin: true,
        deviceName: 'Kitchen',
      );

  Future<void> pumpUntil(WidgetTester tester, bool Function() done, {int tries = 250}) async {
    for (var i = 0; i < tries && !done(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<AppHarness> bootSolo(WidgetTester tester, HubApi api, Directory storage, {SyncClient Function(DearthDb db)? syncClientFor}) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pathChannel, (call) async => switch (call.method) {
          'getDownloadsDirectory' => storage.path,
          'getApplicationDocumentsDirectory' => storage.path,
          'getTemporaryDirectory' => storage.path,
          _ => null,
        });
    addTearDown(() {
      messenger.setMockMethodCallHandler(pathChannel, null);
    });
    final h = await AppHarness.boot(
      tester,
      overrides: [
        initialSessionProvider.overrideWithValue(soloSession()),
        hubApiProvider.overrideWithValue(api),
        syncClientProvider.overrideWith((ref) => syncClientFor?.call(ref.watch(dbProvider))),
      ],
    );
    await h.settle(12);
    h.container.read(routerProvider).go('/settings/hub');
    await h.settle(10);
    return h;
  }

  Map<String, Object?> status() => {
        'hub': {'version': '1.0.0', 'seq': 2, 'dbBytes': 4096},
        'devices': <Object?>[],
        'pendingPairings': <Object?>[],
      };

  DListRow rowFor(WidgetTester tester, String id) =>
      tester.widgetList<DListRow>(find.byType(DListRow)).singleWhere((r) => r.id == id);

  testWidgets('OPS-9: backup shows busy progress, disables rows, ignores double taps, keeps the PIN-stripped message and surfaces errors', (tester) async {
    final handle = tester.ensureSemantics();
    final downloads = Directory.systemTemp.createTempSync('dearth-hub-downloads-');
    addTearDown(() {
      if (downloads.existsSync()) downloads.deleteSync(recursive: true);
    });
    final gate = Completer<void>();
    var exports = 0;
    var failExport = false;
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/status') {
          return http.Response(jsonEncode(status()), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'GET' && req.url.path == '/api/admin/export') {
          exports++;
          if (failExport) {
            return http.Response(jsonEncode({'error': 'disk_full', 'message': 'The disk is full'}), 500, headers: {'content-type': 'application/json'});
          }
          await gate.future;
          return http.Response(
            jsonEncode({
              'schema': 7,
              'tables': {
                'households': [
                  {'id': 'household', 'name': 'The Test Family'},
                ],
              },
              'blobs': <Object?>[],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await bootSolo(tester, api, downloads);

    expect(byId('hub.solo.backup'), findsOneWidget);
    await tester.ensureVisible(byId('hub.solo.backup'));
    await tester.tap(byId('hub.solo.backup'));
    await pumpUntil(tester, () => exports == 1 && byId('hub.solo.progress').evaluate().isNotEmpty);

    expect(exports, 1);
    expect(byId('hub.solo.progress'), findsOneWidget);
    expect(rowFor(tester, 'hub.solo.backup').onTap, isNull, reason: 'backup row is disabled while running');
    expect(rowFor(tester, 'hub.solo.restore').onTap, isNull, reason: 'restore cannot race a running backup');
    expect(rowFor(tester, 'hub.move').onTap, isNull);
    // A double tap while busy must not start a second export.
    await tester.tap(byId('hub.solo.backup'), warnIfMissed: false);
    await h.settle(3);
    expect(exports, 1);

    gate.complete();
    await pumpUntil(tester, () => byId('hub.solo.backup.done').evaluate().isNotEmpty);
    expect(byId('hub.solo.backup.done'), findsOneWidget);
    expect(find.textContaining('no grown-up PINs'), findsOneWidget, reason: 'the PIN-stripped backup message is preserved');
    expect(find.textContaining('You will set fresh PINs after restoring'), findsOneWidget);
    final saved = Directory(p.join(downloads.path, 'Dearth Backups')).listSync().whereType<File>().where((f) => f.path.endsWith('.jsonl')).toList();
    expect(saved, hasLength(1));
    expect(saved.single.readAsStringSync(), isNot(contains('pin_hash')));

    await tester.tap(byId('hub.solo.backup.ok'));
    await h.settle(5);
    expect(byId('hub.solo.progress'), findsNothing);
    expect(rowFor(tester, 'hub.solo.backup').onTap, isNotNull, reason: 'the row is enabled again after finishing');

    // Errors are surfaced inline as well as in a toast, and busy clears.
    failExport = true;
    await tester.tap(byId('hub.solo.backup'));
    await pumpUntil(tester, () => byId('hub.solo.error').evaluate().isNotEmpty);
    expect(byId('hub.solo.error'), findsOneWidget);
    expect(find.textContaining('Backup failed: The disk is full'), findsWidgets);
    expect(byId('hub.solo.progress'), findsNothing);
    expect(rowFor(tester, 'hub.solo.backup').onTap, isNotNull);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-9/SEC-6: restore is single-flight, busy while importing, and locks grown-up mode until a fresh PIN is set', (tester) async {
    final handle = tester.ensureSemantics();
    final downloads = Directory.systemTemp.createTempSync('dearth-hub-downloads-');
    addTearDown(() {
      if (downloads.existsSync()) downloads.deleteSync(recursive: true);
    });
    final backupsDir = Directory(p.join(downloads.path, 'Dearth Backups'))..createSync(recursive: true);
    const backupName = 'dearth-solo-backup-2026-12-27T12-00-00.jsonl';
    File(p.join(backupsDir.path, backupName)).writeAsStringSync(
      '${jsonEncode({
            'format': kSoloBackupFormat,
            'version': kSoloBackupVersion,
            'export': {
              'schema': 7,
              'tables': {
                'profiles': [
                  {'id': 'p-mom', 'name': 'Mom', 'role': 'adult'},
                ],
              },
            },
          })}\n',
    );
    final gate = Completer<void>();
    var imports = 0;
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/status') {
          return http.Response(jsonEncode(status()), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
          return http.Response('{"missing":[]}', 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/import') {
          imports++;
          await gate.future;
          return http.Response('{"ok":true,"ops":1}', 200, headers: {'content-type': 'application/json'});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await bootSolo(tester, api, downloads);
    expect(h.container.read(grownUpOpenProvider), isTrue, reason: 'a PIN-less Solo household starts open');

    await tester.ensureVisible(byId('hub.solo.restore'));
    await tester.tap(byId('hub.solo.restore'));
    await pumpUntil(tester, () => byId('hub.solo.restore.sheet').evaluate().isNotEmpty);
    expect(byId('hub.solo.restore.sheet'), findsOneWidget);
    await tester.tap(byId('hub.solo.restore.$backupName'));
    await pumpUntil(tester, () => byId('dialog.confirm.ok').evaluate().isNotEmpty);
    await tester.tap(byId('dialog.confirm.ok'));
    await pumpUntil(tester, () => imports == 1 && byId('hub.solo.progress').evaluate().isNotEmpty);

    expect(imports, 1);
    expect(byId('hub.solo.progress'), findsOneWidget, reason: 'busy progress stays visible while the Hub import runs');
    expect(await tester.runAsync(() => h.db.kvGet('grownup.pinResetRequired')), '1', reason: 'the reset flag is persisted before the Hub import response arrives');
    expect(rowFor(tester, 'hub.solo.restore').onTap, isNull);
    expect(rowFor(tester, 'hub.solo.backup').onTap, isNull);
    await tester.tap(byId('hub.solo.restore'), warnIfMissed: false);
    await h.settle(3);
    expect(imports, 1, reason: 'a second restore cannot start while one is running');

    gate.complete();
    await pumpUntil(tester, () => h.container.read(grownUpProvider).pinResetRequired);
    expect(h.container.read(grownUpProvider).pinResetRequired, isTrue);
    expect(h.container.read(grownUpOpenProvider), isFalse, reason: 'restored household stays locked until a fresh PIN exists');
    expect(h.container.read(grownUpActorProvider), isNull, reason: 'no stale unlocked actor survives restore');
    final toasts = h.container.read(toastProvider).items.map((t) => t.message).join('\n');
    expect(toasts, contains('Set a fresh grown-up PIN'));
    expect(imports, 1);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-9: an invalid backup is refused with an inline error, busy clears and grown-up mode is not locked for a failed restore', (tester) async {
    final handle = tester.ensureSemantics();
    final downloads = Directory.systemTemp.createTempSync('dearth-hub-downloads-');
    addTearDown(() {
      if (downloads.existsSync()) downloads.deleteSync(recursive: true);
    });
    final backupsDir = Directory(p.join(downloads.path, 'Dearth Backups'))..createSync(recursive: true);
    const backupName = 'dearth-solo-backup-2026-12-27T12-01-00.jsonl';
    File(p.join(backupsDir.path, backupName)).writeAsStringSync('{"format":"not-a-dearth-backup"}\n');
    var imports = 0;
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/status') {
          return http.Response(jsonEncode(status()), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/import') {
          imports++;
          return http.Response('{"ok":true,"ops":1}', 200, headers: {'content-type': 'application/json'});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await bootSolo(tester, api, downloads);

    await tester.ensureVisible(byId('hub.solo.restore'));
    await tester.tap(byId('hub.solo.restore'));
    await pumpUntil(tester, () => byId('hub.solo.restore.sheet').evaluate().isNotEmpty);
    await tester.tap(byId('hub.solo.restore.$backupName'));
    await pumpUntil(tester, () => byId('dialog.confirm.ok').evaluate().isNotEmpty);
    await tester.tap(byId('dialog.confirm.ok'));
    await pumpUntil(tester, () => byId('hub.solo.error').evaluate().isNotEmpty);

    expect(imports, 0, reason: 'an invalid backup is refused during the scan before import');
    expect(byId('hub.solo.error'), findsOneWidget);
    expect(find.textContaining('Restore failed: Not a Dearth backup file'), findsWidgets);
    expect(byId('hub.solo.progress'), findsNothing);
    expect(rowFor(tester, 'hub.solo.restore').onTap, isNotNull, reason: 'busy clears after a failed restore');
    expect(h.container.read(grownUpProvider).pinResetRequired, isFalse, reason: 'a proven pre-import failure rolls back the armed PIN reset');
    expect(h.container.read(grownUpProvider).restoreInProgress, isFalse, reason: 'a proven pre-import failure clears the restore latch');
    expect(h.container.read(grownUpOpenProvider), isTrue, reason: 'the normal PIN-less gate is restored');
    expect(await tester.runAsync(() => h.db.kvGet('grownup.pinResetRequired')), isNull, reason: 'the persisted reset flag is cleared on a failed restore');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-9/SEC-1: a Hub failure before import clears the armed PIN reset and restores the normal gate', (tester) async {
    final handle = tester.ensureSemantics();
    final downloads = Directory.systemTemp.createTempSync('dearth-hub-downloads-');
    addTearDown(() {
      if (downloads.existsSync()) downloads.deleteSync(recursive: true);
    });
    final backupsDir = Directory(p.join(downloads.path, 'Dearth Backups'))..createSync(recursive: true);
    const backupName = 'dearth-solo-backup-2026-12-27T12-02-00.jsonl';
    final bytes = utf8.encode('picture bytes');
    final sha = crypto.sha256.convert(bytes).toString();
    File(p.join(backupsDir.path, backupName)).writeAsStringSync(
      '${jsonEncode({
            'format': kSoloBackupFormat,
            'version': kSoloBackupVersion,
            'export': {
              'schema': 7,
              'tables': {
                'profiles': [
                  {
                    'id': 'p-mom',
                    'name': 'Mom',
                    'role': 'adult',
                    'avatar_blob': jsonEncode({'sha': sha}),
                  },
                ],
              },
            },
          })}\n${jsonEncode({'sha': sha, 'mime': 'image/png', 'origin': null, 'data': base64Encode(bytes)})}\n',
    );
    final gate = Completer<void>();
    var missingCalls = 0;
    var puts = 0;
    var imports = 0;
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/status') {
          return http.Response(jsonEncode(status()), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
          missingCalls++;
          await gate.future;
          final shas = [for (final s in (jsonDecode(req.body) as Map<String, Object?>)['shas']! as List) '$s'];
          return http.Response(jsonEncode({'missing': shas}), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'PUT' && req.url.path.startsWith('/api/admin/blobs/')) {
          puts++;
          return http.Response(jsonEncode({'error': 'disk_full', 'message': 'The disk is full'}), 500, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/import') {
          imports++;
          return http.Response('{"ok":true,"ops":1}', 200, headers: {'content-type': 'application/json'});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await bootSolo(tester, api, downloads);

    await tester.ensureVisible(byId('hub.solo.restore'));
    await tester.tap(byId('hub.solo.restore'));
    await pumpUntil(tester, () => byId('hub.solo.restore.sheet').evaluate().isNotEmpty);
    await tester.tap(byId('hub.solo.restore.$backupName'));
    await pumpUntil(tester, () => byId('dialog.confirm.ok').evaluate().isNotEmpty);
    await tester.tap(byId('dialog.confirm.ok'));
    await pumpUntil(tester, () => missingCalls == 1);

    expect(missingCalls, 1);
    expect(byId('hub.solo.progress'), findsOneWidget, reason: 'busy progress stays visible during preflight');
    expect(await tester.runAsync(() => h.db.kvGet('grownup.pinResetRequired')), isNull, reason: 'the reset flag is armed only after preflight, immediately before the Hub import');

    gate.complete();
    await pumpUntil(tester, () => byId('hub.solo.error').evaluate().isNotEmpty);
    expect(puts, 1);
    expect(imports, 0, reason: 'the upload failed before the import step');
    expect(byId('hub.solo.error'), findsOneWidget);
    expect(find.textContaining('Restore failed: The disk is full'), findsWidgets);
    expect(byId('hub.solo.progress'), findsNothing);
    expect(rowFor(tester, 'hub.solo.restore').onTap, isNotNull, reason: 'busy clears after a failed restore');
    expect(h.container.read(grownUpProvider).pinResetRequired, isFalse, reason: 'a proven pre-import failure leaves the normal gate');
    expect(h.container.read(grownUpProvider).restoreInProgress, isFalse, reason: 'a proven pre-import failure clears the restore latch');
    expect(h.container.read(grownUpOpenProvider), isTrue, reason: 'the normal PIN-less gate is restored');
    expect(await tester.runAsync(() => h.db.kvGet('grownup.pinResetRequired')), isNull);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-9: the restore busy label and disabled rows start only after the backup is confirmed', (tester) async {
    final handle = tester.ensureSemantics();
    final downloads = Directory.systemTemp.createTempSync('dearth-hub-downloads-');
    addTearDown(() {
      if (downloads.existsSync()) downloads.deleteSync(recursive: true);
    });
    final backupsDir = Directory(p.join(downloads.path, 'Dearth Backups'))..createSync(recursive: true);
    const backupName = 'dearth-solo-backup-2026-12-27T12-04-00.jsonl';
    File(p.join(backupsDir.path, backupName)).writeAsStringSync(
      '${jsonEncode({
            'format': kSoloBackupFormat,
            'version': kSoloBackupVersion,
            'export': {
              'schema': 7,
              'tables': {
                'profiles': [
                  {'id': 'p-mom', 'name': 'Mom', 'role': 'adult'},
                ],
              },
            },
          })}\n',
    );
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/status') {
          return http.Response(jsonEncode(status()), 200, headers: {'content-type': 'application/json'});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await bootSolo(tester, api, downloads);

    await tester.ensureVisible(byId('hub.solo.restore'));
    await tester.tap(byId('hub.solo.restore'));
    await pumpUntil(tester, () => byId('hub.solo.restore.sheet').evaluate().isNotEmpty);
    await h.settle(6);
    expect(byId('hub.solo.progress'), findsNothing, reason: 'no progress while picking a backup');
    expect(rowFor(tester, 'hub.solo.restore').onTap, isNull, reason: 'single-flight guard while picking');
    await tester.tap(byId('sheet.close'));
    await h.settle(5);
    expect(byId('hub.solo.progress'), findsNothing, reason: 'cancelling the picker never flashes progress');
    expect(rowFor(tester, 'hub.solo.restore').onTap, isNotNull);

    await tester.tap(byId('hub.solo.restore'));
    await pumpUntil(tester, () => byId('hub.solo.restore.sheet').evaluate().isNotEmpty);
    await h.settle(6);
    await tester.tap(byId('hub.solo.restore.$backupName'));
    await pumpUntil(tester, () => byId('dialog.confirm.ok').evaluate().isNotEmpty);
    await h.settle(5);
    expect(byId('hub.solo.progress'), findsNothing, reason: 'no progress while confirming');
    await tester.tap(byId('dialog.cancel'));
    await h.settle(5);
    expect(byId('hub.solo.progress'), findsNothing, reason: 'cancelling the confirm never flashes progress');
    expect(rowFor(tester, 'hub.solo.restore').onTap, isNotNull);
    expect(await tester.runAsync(() => h.db.kvGet('grownup.pinResetRequired')), isNull, reason: 'cancelled restore never arms the reset flag');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-9: a 4xx rejection from the Hub import is proven pre-commit, so the armed reset flag is cleared', (tester) async {
    final handle = tester.ensureSemantics();
    final downloads = Directory.systemTemp.createTempSync('dearth-hub-downloads-');
    addTearDown(() {
      if (downloads.existsSync()) downloads.deleteSync(recursive: true);
    });
    final backupsDir = Directory(p.join(downloads.path, 'Dearth Backups'))..createSync(recursive: true);
    const backupName = 'dearth-solo-backup-2026-12-27T12-05-00.jsonl';
    File(p.join(backupsDir.path, backupName)).writeAsStringSync(
      '${jsonEncode({
            'format': kSoloBackupFormat,
            'version': kSoloBackupVersion,
            'export': {
              'schema': 7,
              'tables': {
                'profiles': [
                  {'id': 'p-mom', 'name': 'Mom', 'role': 'adult'},
                ],
              },
            },
          })}\n',
    );
    late AppHarness h;
    String? flagAtImport;
    var imports = 0;
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/status') {
          return http.Response(jsonEncode(status()), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
          return http.Response('{"missing":[]}', 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/import') {
          imports++;
          flagAtImport = await h.db.kvGet('grownup.pinResetRequired');
          return http.Response('{"error":"bad_backup","message":"The backup was rejected"}', 400, headers: {'content-type': 'application/json'});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    h = await bootSolo(tester, api, downloads);

    await tester.ensureVisible(byId('hub.solo.restore'));
    await tester.tap(byId('hub.solo.restore'));
    await pumpUntil(tester, () => byId('hub.solo.restore.sheet').evaluate().isNotEmpty);
    await tester.tap(byId('hub.solo.restore.$backupName'));
    await pumpUntil(tester, () => byId('dialog.confirm.ok').evaluate().isNotEmpty);
    await tester.tap(byId('dialog.confirm.ok'));
    await pumpUntil(tester, () => byId('hub.solo.error').evaluate().isNotEmpty);

    expect(imports, 1);
    expect(flagAtImport, '1', reason: 'the reset flag is persisted immediately before the Hub import call');
    expect(find.textContaining('Restore failed: The backup was rejected'), findsWidgets);
    expect(h.container.read(grownUpProvider).pinResetRequired, isFalse);
    expect(h.container.read(grownUpOpenProvider), isTrue);
    expect(await tester.runAsync(() => h.db.kvGet('grownup.pinResetRequired')), isNull, reason: 'a definite 4xx rejection rolls the flag back');
    expect(byId('hub.solo.progress'), findsNothing);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-9/SEC-1: child-only recovery “Restore another backup” keeps the PIN-reset gate set', (tester) async {
    final handle = tester.ensureSemantics();
    final downloads = Directory.systemTemp.createTempSync('dearth-hub-downloads-');
    addTearDown(() {
      if (downloads.existsSync()) downloads.deleteSync(recursive: true);
    });
    final backupsDir = Directory(p.join(downloads.path, 'Dearth Backups'))..createSync(recursive: true);
    const backupName = 'dearth-solo-backup-2026-12-27T12-06-00.jsonl';
    File(p.join(backupsDir.path, backupName)).writeAsStringSync(
      '${jsonEncode({
            'format': kSoloBackupFormat,
            'version': kSoloBackupVersion,
            'export': {
              'schema': 7,
              'tables': {
                'profiles': [
                  {'id': 'p-ava', 'name': 'Ava', 'role': 'child'},
                ],
              },
            },
          })}\n',
    );
    var imports = 0;
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/status') {
          return http.Response(jsonEncode(status()), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
          return http.Response('{"missing":[]}', 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/import') {
          imports++;
          return http.Response('{"ok":true,"ops":1}', 200, headers: {'content-type': 'application/json'});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await bootSolo(tester, api, downloads);
    await tester.runAsync(() => h.container.read(grownUpProvider.notifier).requirePinReset(restoreConfirmed: true));
    await h.settle(4);
    expect(byId('settings.pinreset'), findsOneWidget);
    expect(byId('settings.pinreset.noadult'), findsOneWidget);
    expect(byId('settings.pinreset.restore'), findsOneWidget);

    // Cancelling the recovery-scoped picker leaves the gate exactly as it was.
    await tester.ensureVisible(byId('settings.pinreset.restore'));
    await tester.tap(byId('settings.pinreset.restore'));
    await pumpUntil(tester, () => byId('hub.solo.restore.sheet').evaluate().isNotEmpty);
    await h.settle(6);
    await tester.tap(byId('sheet.close'));
    await h.settle(4);
    expect(byId('settings.pinreset'), findsOneWidget);
    expect(h.container.read(grownUpProvider).pinResetRequired, isTrue);
    expect(await tester.runAsync(() => h.db.kvGet('grownup.pinResetRequired')), '1');
    expect(imports, 0);

    // Selecting another backup for a child-only household still ends on the
    // PIN-reset panel with the gate set (never opens Settings).
    await tester.ensureVisible(byId('settings.pinreset.restore'));
    await tester.tap(byId('settings.pinreset.restore'));
    await pumpUntil(tester, () => byId('hub.solo.restore.sheet').evaluate().isNotEmpty);
    await h.settle(6);
    await tester.tap(byId('hub.solo.restore.$backupName'));
    await pumpUntil(tester, () => byId('dialog.confirm.ok').evaluate().isNotEmpty);
    await h.settle(5);
    await tester.tap(byId('dialog.confirm.ok'));
    await pumpUntil(tester, () => imports == 1);
    await h.settle(6);
    expect(imports, 1);
    expect(h.container.read(grownUpProvider).pinResetRequired, isTrue);
    expect(h.container.read(grownUpOpenProvider), isFalse);
    expect(h.container.read(grownUpActorProvider), isNull);
    expect(await tester.runAsync(() => h.db.kvGet('grownup.pinResetRequired')), '1');
    expect(byId('settings.pinreset'), findsOneWidget);
    expect(byId('screen.settings.locked'), findsNothing);
    expect(byId('hub.leave'), findsNothing);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-9/SEC-1: a lost import response after the Hub commits keeps the restored household locked for a fresh PIN', (tester) async {
    final handle = tester.ensureSemantics();
    final downloads = Directory.systemTemp.createTempSync('dearth-hub-downloads-');
    addTearDown(() {
      if (downloads.existsSync()) downloads.deleteSync(recursive: true);
    });
    final backupsDir = Directory(p.join(downloads.path, 'Dearth Backups'))..createSync(recursive: true);
    const backupName = 'dearth-solo-backup-2026-12-27T12-03-00.jsonl';
    File(p.join(backupsDir.path, backupName)).writeAsStringSync(
      '${jsonEncode({
            'format': kSoloBackupFormat,
            'version': kSoloBackupVersion,
            'export': {
              'schema': 7,
              'tables': {
                'profiles': [
                  {'id': 'p-mom', 'name': 'Mom', 'role': 'adult'},
                ],
              },
            },
          })}\n',
    );
    var imports = 0;
    var committed = false;
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/status') {
          return http.Response(jsonEncode(status()), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
          return http.Response('{"missing":[]}', 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/import') {
          imports++;
          committed = true; // The Hub commits, then the response is lost.
          throw http.ClientException('connection lost after commit');
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await bootSolo(tester, api, downloads);

    await tester.ensureVisible(byId('hub.solo.restore'));
    await tester.tap(byId('hub.solo.restore'));
    await pumpUntil(tester, () => byId('hub.solo.restore.sheet').evaluate().isNotEmpty);
    await tester.tap(byId('hub.solo.restore.$backupName'));
    await pumpUntil(tester, () => byId('dialog.confirm.ok').evaluate().isNotEmpty);
    await tester.tap(byId('dialog.confirm.ok'));
    await pumpUntil(tester, () => imports == 1 && h.container.read(grownUpProvider).pinResetRequired);

    expect(imports, 1);
    expect(committed, isTrue);
    final toasts = h.container.read(toastProvider).items.map((t) => t.message).join('\n');
    expect(toasts, contains('Restore failed:'), reason: 'the lost response is reported while the gate locks');
    expect(byId('hub.solo.progress'), findsNothing);
    expect(h.container.read(grownUpProvider).pinResetRequired, isTrue, reason: 'an ambiguous post-commit failure stays fail-closed');
    expect(h.container.read(grownUpOpenProvider), isFalse);
    expect(h.container.read(grownUpActorProvider), isNull);
    expect(await tester.runAsync(() => h.db.kvGet('grownup.pinResetRequired')), '1');
    expect(byId('settings.pinreset'), findsOneWidget, reason: 'Settings asks for a fresh PIN instead of leaving the household open');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-9/P1: ambiguous restore failure reconciles with the Hub and keeps the existing-PIN path when the import did not commit', (tester) async {
    final handle = tester.ensureSemantics();
    final downloads = Directory.systemTemp.createTempSync('dearth-hub-downloads-');
    addTearDown(() {
      if (downloads.existsSync()) downloads.deleteSync(recursive: true);
    });
    final backupsDir = Directory(p.join(downloads.path, 'Dearth Backups'))..createSync(recursive: true);
    const backupName = 'dearth-solo-backup-2026-12-27T12-07-00.jsonl';
    File(p.join(backupsDir.path, backupName)).writeAsStringSync(
      '${jsonEncode({
            'format': kSoloBackupFormat,
            'version': kSoloBackupVersion,
            'export': {
              'schema': 7,
              'tables': {
                'profiles': [
                  {'id': 'p-new', 'name': 'New', 'role': 'adult'},
                ],
              },
            },
          })}\n',
    );
    var imports = 0;
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/status') {
          return http.Response(jsonEncode(status()), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
          return http.Response('{"missing":[]}', 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/import') {
          imports++;
          // Network drops before the Hub commits: the old household stays.
          throw http.ClientException('connection refused');
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await bootSolo(tester, api, downloads, syncClientFor: (db) => _StaticSyncClient(db, refreshOk: true));
    await h.write((w) => [
          w.op('profiles', 'p-old', {'name': 'Old', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1), 'sort_key': 'a'}),
        ]);
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    h.container.read(routerProvider).go('/settings/hub');
    await h.settle(6);

    await tester.ensureVisible(byId('hub.solo.restore'));
    await tester.tap(byId('hub.solo.restore'));
    await pumpUntil(tester, () => byId('hub.solo.restore.sheet').evaluate().isNotEmpty);
    await tester.tap(byId('hub.solo.restore.$backupName'));
    await pumpUntil(tester, () => byId('dialog.confirm.ok').evaluate().isNotEmpty);
    await tester.tap(byId('dialog.confirm.ok'));
    await pumpUntil(tester, () => imports == 1 && h.container.read(grownUpProvider).pinResetRequired);

    expect(h.container.read(grownUpProvider).pinResetConfirmed, isFalse, reason: 'the Hub did not commit a PIN-less restore, so the existing-PIN path stays');
    expect(h.container.read(grownUpProvider).pinResetSyncPending, isFalse);
    expect(h.container.read(grownUpProvider).pinResetRequired, isTrue);
    expect(byId('settings.pinreset.existingpin'), findsOneWidget);
    expect(byId('settings.pinreset.pad'), findsNothing);
    expect(byId('settings.pinreset.restore'), findsOneWidget, reason: 'restore another backup is reachable');
    await tester.ensureVisible(byId('settings.pinreset.useExisting'));
    await tester.tap(byId('settings.pinreset.useExisting'));
    await h.settle(6);
    expect(h.container.read(grownUpProvider).pinResetRequired, isFalse);
    expect(byId('screen.settings.locked'), findsOneWidget);
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue, reason: 'the existing adult PIN unlocks after recovery');
    expect(h.container.read(grownUpOpenProvider), isTrue);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-9/SEC-1: live sync ops clearing PIN hashes during the Hub import cannot open the grown-up gate', (tester) async {
    final handle = tester.ensureSemantics();
    final downloads = Directory.systemTemp.createTempSync('dearth-hub-downloads-');
    addTearDown(() {
      if (downloads.existsSync()) downloads.deleteSync(recursive: true);
    });
    final backupsDir = Directory(p.join(downloads.path, 'Dearth Backups'))..createSync(recursive: true);
    const backupName = 'dearth-solo-backup-2026-12-27T12-09-00.jsonl';
    File(p.join(backupsDir.path, backupName)).writeAsStringSync(
      '${jsonEncode({
            'format': kSoloBackupFormat,
            'version': kSoloBackupVersion,
            'export': {
              'schema': 7,
              'tables': {
                'profiles': [
                  {'id': 'p-new', 'name': 'New', 'role': 'adult'},
                ],
              },
            },
          })}\n',
    );
    final importStarted = Completer<void>();
    final gate = Completer<void>();
    var imports = 0;
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/status') {
          return http.Response(jsonEncode(status()), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
          return http.Response('{"missing":[]}', 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/import') {
          imports++;
          if (!importStarted.isCompleted) importStarted.complete();
          await gate.future;
          return http.Response('{"ok":true,"ops":1}', 200, headers: {'content-type': 'application/json'});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await bootSolo(tester, api, downloads);
    await h.write((w) => [
          w.op('profiles', 'p-old', {'name': 'Old', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1), 'sort_key': 'a'}),
        ]);
    await pumpUntil(
      tester,
      () => h.container.read(grownUpProvider).policyLoaded && h.container.read(pinsConfiguredProvider).value == true,
    );
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    await h.settle(4);
    expect(h.container.read(grownUpOpenProvider), isTrue);
    h.container.read(routerProvider).go('/settings/hub');
    await h.settle(6);

    await tester.ensureVisible(byId('hub.solo.restore'));
    await tester.tap(byId('hub.solo.restore'));
    await pumpUntil(tester, () => byId('hub.solo.restore.sheet').evaluate().isNotEmpty);
    await tester.tap(byId('hub.solo.restore.$backupName'));
    await pumpUntil(tester, () => byId('dialog.confirm.ok').evaluate().isNotEmpty);
    await tester.tap(byId('dialog.confirm.ok'));
    await pumpUntil(tester, () => importStarted.isCompleted);
    expect(imports, 1);

    // The Hub committed the import and its live sync ops arrive before the
    // HTTP import response: the restored household has no PIN hashes.
    await h.write((w) => [w.op('profiles', 'p-old', {'pin_hash': null})]);
    await pumpUntil(tester, () {
      final people = h.container.read(profilesProvider).value;
      final old = people?.where((p) => p.id == 'p-old').firstOrNull;
      return old != null && (old.pinHash == null || old.pinHash!.isEmpty);
    });
    expect(h.container.read(pinsConfiguredProvider).value, isFalse);
    expect(h.container.read(grownUpProvider).restoreInProgress, isTrue, reason: 'the latch is armed inside onBeforeImport');
    expect(h.container.read(grownUpOpenProvider), isFalse, reason: 'no fail-open window while the import response is pending');
    expect(h.container.read(grownUpUnlockedProvider), isFalse);
    expect(h.container.read(grownUpActorProvider), isNull);
    expect(byId('settings.pinreset'), findsNothing, reason: 'the reset panel waits for the post-import sync barrier');

    gate.complete();
    await pumpUntil(tester, () => h.container.read(grownUpProvider).pinResetRequired);
    expect(h.container.read(grownUpProvider).pinResetRequired, isTrue);
    expect(h.container.read(grownUpOpenProvider), isFalse);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-9/P1: restore success with sync unavailable stays fail-closed with sync retry and restore recovery', (tester) async {
    final handle = tester.ensureSemantics();
    final downloads = Directory.systemTemp.createTempSync('dearth-hub-downloads-');
    addTearDown(() {
      if (downloads.existsSync()) downloads.deleteSync(recursive: true);
    });
    final backupsDir = Directory(p.join(downloads.path, 'Dearth Backups'))..createSync(recursive: true);
    const backupName = 'dearth-solo-backup-2026-12-27T12-08-00.jsonl';
    File(p.join(backupsDir.path, backupName)).writeAsStringSync(
      '${jsonEncode({
            'format': kSoloBackupFormat,
            'version': kSoloBackupVersion,
            'export': {
              'schema': 7,
              'tables': {
                'profiles': [
                  {'id': 'p-new', 'name': 'New', 'role': 'adult'},
                ],
              },
            },
          })}\n',
    );
    var imports = 0;
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/status') {
          return http.Response(jsonEncode(status()), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
          return http.Response('{"missing":[]}', 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/import') {
          imports++;
          return http.Response('{"ok":true,"ops":1}', 200, headers: {'content-type': 'application/json'});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    // syncClientProvider stays null (e.g. clock gate not open yet).
    final h = await bootSolo(tester, api, downloads);
    await h.write((w) => [
          w.op('profiles', 'p-old', {'name': 'Old', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1), 'sort_key': 'a'}),
        ]);
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    h.container.read(routerProvider).go('/settings/hub');
    await h.settle(6);

    await tester.ensureVisible(byId('hub.solo.restore'));
    await tester.tap(byId('hub.solo.restore'));
    await pumpUntil(tester, () => byId('hub.solo.restore.sheet').evaluate().isNotEmpty);
    await tester.tap(byId('hub.solo.restore.$backupName'));
    await pumpUntil(tester, () => byId('dialog.confirm.ok').evaluate().isNotEmpty);
    await tester.tap(byId('dialog.confirm.ok'));
    await pumpUntil(tester, () => imports == 1 && h.container.read(grownUpProvider).pinResetRequired);

    expect(h.container.read(grownUpProvider).pinResetConfirmed, isTrue);
    expect(h.container.read(grownUpProvider).pinResetSyncPending, isTrue);
    expect(byId('settings.pinreset.syncpending'), findsOneWidget);
    expect(byId('settings.pinreset.retry'), findsOneWidget);
    expect(byId('settings.pinreset.restore'), findsOneWidget);
    expect(byId('settings.pinreset.existingpin'), findsNothing, reason: 'no stale existing-PIN shortcut while the restored replica is unverified');
    expect(byId('settings.pinreset.useExisting'), findsNothing);
    expect(byId('settings.pinreset.pad'), findsNothing, reason: 'no pad that cannot pass the sync barrier');
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).setNewPinAfterRestore('1357')), isFalse);
    final rows = (await tester.runAsync(() => h.db.select(h.db.profiles).get()))!;
    final old = rows.singleWhere((p) => p.id == 'p-old');
    expect(verifyPin('2468', old.pinHash!), isTrue, reason: 'the stale local adult PIN was not overwritten');
    expect(h.container.read(grownUpOpenProvider), isFalse);
    await h.shutdown();
    handle.dispose();
  });
}
