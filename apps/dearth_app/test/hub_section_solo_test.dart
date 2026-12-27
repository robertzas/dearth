import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/solo/solo_backup.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'support/app_harness.dart';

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

  Future<AppHarness> bootSolo(WidgetTester tester, HubApi api, Directory storage) async {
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
        syncClientProvider.overrideWithValue(null),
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
    expect(byId('hub.solo.progress'), findsOneWidget);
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
    expect(h.container.read(grownUpProvider).pinResetRequired, isFalse, reason: 'a failed restore does not lock grown-up mode');
    expect(h.container.read(grownUpOpenProvider), isTrue);
    await h.shutdown();
    handle.dispose();
  });
}
