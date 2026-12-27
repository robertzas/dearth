import 'dart:io';

import 'package:dearth_app/app/boot_error.dart';
import 'package:dearth_app/core/boot_log.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/solo/built_in_hub.dart';
import 'package:dearth_app/main.dart' show openDearth, stripResetQuery;
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/app_harness.dart';

/// Boot recovery (OPS-5): persistence of the previous failure, reset from a
/// corrupt database, URL cleanup and the grown-up hold confirmation.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('OPS-5: the previous boot failure is persisted, read back and cleared on success', () async {
    final dir = Directory.systemTemp.createTempSync('dearth-bootlog-');
    bootDirOverride = dir.path;
    addTearDown(() {
      bootDirOverride = null;
      dir.deleteSync(recursive: true);
    });
    expect(await lastBootError(), isNull);
    await recordBootError('Startup failed: database disk image is malformed');
    expect(await lastBootError(), 'Startup failed: database disk image is malformed');
    await recordBootError('x' * 10000);
    expect((await lastBootError())!.length, 4000, reason: 'bounded diagnostic file');
    await clearBootError();
    expect(await lastBootError(), isNull);
  });

  test('OPS-5: reset deletes a corrupt database (+WAL/SHM), built-in Hub data and opens fresh', () async {
    final dir = Directory.systemTemp.createTempSync('dearth-bootreset-');
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final dbFile = File(p.join(dir.path, 'dearth.sqlite'));
    final hubDir = Directory(p.join(dir.path, 'hub'))..createSync(recursive: true);
    File(p.join(hubDir.path, 'secret.key')).writeAsStringSync('old hub');
    bootDirOverride = dir.path;
    builtInHubDirOverride = hubDir.path;
    addTearDown(() async {
      await BuiltInHub.erase();
      builtInHubDirOverride = null;
      bootDirOverride = null;
      debugDefaultTargetPlatformOverride = previousPlatform;
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    // A corrupt replica plus its WAL/SHM sidecars: opening it fails, so the
    // old reset path (open, then sessions.wipe()) could never recover.
    dbFile.writeAsBytesSync(List<int>.filled(4096, 0x5A));
    File('${dbFile.path}-wal').writeAsBytesSync(List<int>.filled(1024, 0x5A));
    File('${dbFile.path}-shm').writeAsBytesSync(List<int>.filled(1024, 0x5A));
    DearthDb openDb() => DearthDb(NativeDatabase(dbFile));

    await expectLater(openDearth(openDb: openDb), throwsA(anything), reason: 'the corrupt file is the failure under test');
    expect(dbFile.existsSync(), isTrue);

    await recordBootError('Startup failed: corrupt');
    final container = await openDearth(reset: true, openDb: openDb);
    expect(container.read(sessionProvider).isReady, isFalse, reason: 'a fresh replica is unpaired');
    expect(dbFile.existsSync(), isTrue, reason: 'a fresh database file was created');
    expect(hubDir.existsSync(), isFalse, reason: 'the built-in Hub data is erased');
    expect(await lastBootError(), isNull, reason: 'a successful boot clears the recorded failure');
    final db = container.read(dbProvider);
    container.dispose();
    await db.close();
  });

  test('OPS-5: ?reset=1 is always stripped, keeping other parameters and the hash route', () {
    expect(stripResetQuery(Uri.parse('http://hub.local/?reset=1')).toString(), 'http://hub.local/');
    expect(
      stripResetQuery(Uri.parse('http://hub.local/?reset=1&demo=1&now=2026-10-03T08%3A30#/settings/household')).toString(),
      'http://hub.local/?demo=1&now=2026-10-03T08%3A30#/settings/household',
    );
    expect(stripResetQuery(Uri.parse('http://hub.local/?demo=1#/')).toString(), 'http://hub.local/?demo=1#/');
    expect(stripResetQuery(Uri.parse('http://hub.local/?reset=1')).queryParameters.containsKey('reset'), isFalse);
  });

  testWidgets('OPS-5: Start over needs a 3-second hold and shows the previous failure', (tester) async {
    var resets = 0;
    await tester.pumpWidget(BootErrorApp(
      error: StateError('malformed'),
      stack: StackTrace.current,
      lastError: 'previous boom',
      onReset: () async => resets++,
    ));
    expect(find.text('Previous failure: previous boom'), findsOneWidget);
    await tester.tap(find.text('Start over / re-pair'));
    await tester.pumpAndSettle();
    final hold = byId('boot.reset.hold');
    expect(hold, findsOneWidget);

    // A plain tap can never erase the device.
    await tester.tap(hold);
    await tester.pumpAndSettle();
    expect(byId('boot.reset.hold'), findsOneWidget, reason: 'dialog stays open after a tap');
    expect(resets, 0);

    final g = await tester.startGesture(tester.getCenter(hold));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3, milliseconds: 100));
    await g.up();
    await tester.pumpAndSettle();
    expect(resets, 1);
    expect(byId('boot.reset.hold'), findsNothing);
  });
}
