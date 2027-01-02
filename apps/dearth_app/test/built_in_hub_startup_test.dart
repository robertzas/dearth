import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/core/solo/built_in_hub.dart';
import 'package:dearth_app/core/solo/built_in_hub_io.dart' as io;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Future<void> _until(FutureOr<bool> Function() done) async {
  final watch = Stopwatch()..start();
  while (!await done()) {
    if (watch.elapsed > const Duration(seconds: 10)) fail('it never happened');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// Built-in Solo Hub startup failure handling (HUB-13): only an occupied port
/// falls back to an ephemeral one; other failures surface as themselves.
void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dearth-builtin-startup-');
    builtInHubDirOverride = p.join(tmp.path, 'hub');
  });

  tearDown(() async {
    await BuiltInHub.erase();
    builtInHubDirOverride = null;
    await tmp.delete(recursive: true);
  });

  test('only EADDRINUSE/as-address-in-use socket errors are classified as bind conflicts', () {
    expect(io.isAddressInUseError(const SocketException('Failed to create server socket', osError: OSError('Address already in use', 98))), isTrue);
    expect(io.isAddressInUseError(const SocketException('bind failed: address already in use')), isTrue);
    expect(
      io.isAddressInUseError(const SocketException('Failed to create server socket', osError: OSError('The shared flag to bind() needs to be `true` if binding multiple times on the same (address, port) combination.'))),
      isTrue,
      reason: 'Dart on Linux reports a taken port this way',
    );
    expect(io.isAddressInUseError(const SocketException('Failed to create server socket', osError: OSError('Permission denied', 13))), isFalse);
    expect(io.isAddressInUseError(const SocketException('Connection refused')), isFalse);
    expect(io.isAddressInUseError(StateError('database migration failed')), isFalse);
  });

  test('a stolen preferred port falls back to an ephemeral port', () async {
    final blocker = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(blocker.close);
    final hub = await BuiltInHub.start(port: blocker.port, timezone: 'UTC');
    addTearDown(hub.stop);
    expect(hub.url.port, isNot(blocker.port));
    expect(hub.url.host, '127.0.0.1');
  });

  test('a non-bind startup failure (corrupt database) is reported, not retried as a port conflict', () async {
    await Directory(builtInHubDirOverride!).create(recursive: true);
    File(p.join(builtInHubDirOverride!, 'dearth.db')).writeAsBytesSync(utf8.encode('this is not a sqlite database'));
    final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = free.port;
    await free.close();
    await expectLater(
      BuiltInHub.start(port: port, timezone: 'UTC'),
      throwsA(isA<StateError>().having((e) => e.message, 'message', isNotEmpty)),
    );
    expect(BuiltInHub.current, isNull);
  });

  test('HUB-2: Solo stop requests job stop, waits for a held job, then exits cleanly and releases resources', () async {
    final hubDir = builtInHubDirOverride!;
    final hub = await io.start(timezone: 'UTC', debugHeldJob: true);
    addTearDown(() async {
      final release = File(p.join(hubDir, 'held.release'));
      if (!release.existsSync()) release.writeAsStringSync('1');
      await hub.stop().timeout(const Duration(seconds: 10));
    });
    expect(File(p.join(hubDir, 'held.started')).existsSync(), isTrue);
    var exited = false;
    unawaited(hub.exited.then((_) => exited = true));
    var stopped = false;
    final stopping = hub.stop().then((_) => stopped = true);
    await _until(() => File(p.join(hubDir, 'held.stop-requested')).existsSync());
    expect(stopped, isFalse, reason: 'the Hub waits for the held job before exiting');
    expect(exited, isFalse, reason: 'the isolate is not killed mid-write');
    expect(BuiltInHub.current, isNull);

    File(p.join(hubDir, 'held.release')).writeAsStringSync('1');
    await stopping.timeout(const Duration(seconds: 10));
    expect(stopped, isTrue);
    expect(exited, isTrue);
    expect(File(p.join(hubDir, 'held.done')).existsSync(), isTrue, reason: 'the held job finished before the isolate exited');

    // The database and data-directory lock were released cleanly.
    final again = await io.start(timezone: 'UTC').timeout(const Duration(seconds: 10));
    await again.stop().timeout(const Duration(seconds: 10));
  });

  test('HUB-2: Solo erase waits for the held job and isolate exit before deleting the data folder', () async {
    final hubDir = builtInHubDirOverride!;
    final hub = await io.start(timezone: 'UTC', debugHeldJob: true);
    addTearDown(() async {
      if (Directory(hubDir).existsSync()) {
        final release = File(p.join(hubDir, 'held.release'));
        if (!release.existsSync()) release.writeAsStringSync('1');
      }
      await BuiltInHub.erase().timeout(const Duration(seconds: 10));
    });
    expect(Directory(hubDir).existsSync(), isTrue);
    var exited = false;
    unawaited(hub.exited.then((_) => exited = true));
    var erased = false;
    final erasing = BuiltInHub.erase().then((_) => erased = true);
    await _until(() => File(p.join(hubDir, 'held.stop-requested')).existsSync());
    expect(erased, isFalse, reason: 'erase waits for the Hub isolate to exit');
    expect(exited, isFalse);
    expect(Directory(hubDir).existsSync(), isTrue, reason: 'the data folder is not deleted under a live isolate');

    File(p.join(hubDir, 'held.release')).writeAsStringSync('1');
    await erasing.timeout(const Duration(seconds: 10));
    expect(erased, isTrue);
    expect(Directory(hubDir).existsSync(), isFalse);
  });

  test('HUB-2: a held job that ignores stop is force-terminated after the grace, bounded and release-safe', () async {
    final hubDir = builtInHubDirOverride!;
    final hub = await io.start(timezone: 'UTC', debugHeldJob: true, debugStopGrace: const Duration(milliseconds: 250));
    var exited = false;
    unawaited(hub.exited.then((_) => exited = true));
    await hub.stop().timeout(const Duration(seconds: 5));
    expect(BuiltInHub.current, isNull);
    expect(exited, isTrue);
    expect(File(p.join(hubDir, 'held.stop-requested')).existsSync(), isTrue);
    expect(File(p.join(hubDir, 'held.done')).existsSync(), isFalse, reason: 'the stuck job never finished');
    // The forced stop still left the data directory/DB reusable.
    final again = await io.start(timezone: 'UTC').timeout(const Duration(seconds: 10));
    await again.stop().timeout(const Duration(seconds: 10));
  });

  test('HUB-2: Solo erase is bounded for a stuck job and still deletes only after the isolate exits', () async {
    final hubDir = builtInHubDirOverride!;
    final hub = await io.start(timezone: 'UTC', debugHeldJob: true, debugStopGrace: const Duration(milliseconds: 250));
    var exited = false;
    unawaited(hub.exited.then((_) => exited = true));
    await BuiltInHub.erase().timeout(const Duration(seconds: 5));
    expect(exited, isTrue);
    expect(Directory(hubDir).existsSync(), isFalse);
    expect(File(p.join(hubDir, 'held.done')).existsSync(), isFalse);
  });

  test('HUB-2: default Solo stop grace lets a held job longer than the old 5s kill finish cleanly', () async {
    final hubDir = builtInHubDirOverride!;
    final hub = await io.start(timezone: 'UTC', debugHeldJob: true);
    addTearDown(() async {
      final release = File(p.join(hubDir, 'held.release'));
      if (!release.existsSync()) release.writeAsStringSync('1');
      await hub.stop().timeout(const Duration(seconds: 10));
    });
    var exited = false;
    unawaited(hub.exited.then((_) => exited = true));
    var stopped = false;
    final stopping = hub.stop().then((_) => stopped = true);
    await _until(() => File(p.join(hubDir, 'held.stop-requested')).existsSync());
    // Longer than the old 5 s force-kill default: the Hub must still be
    // draining the held job, not killed mid-write.
    await Future<void>.delayed(const Duration(milliseconds: 5200));
    expect(stopped, isFalse);
    expect(exited, isFalse, reason: 'the default grace is not shorter than the Hub drain');

    File(p.join(hubDir, 'held.release')).writeAsStringSync('1');
    await stopping.timeout(const Duration(seconds: 10));
    expect(stopped, isTrue);
    expect(exited, isTrue);
    expect(File(p.join(hubDir, 'held.done')).existsSync(), isTrue, reason: 'the held job finished before the isolate exited');
  });

  test('HUB-2: a failed forced stop resets the latch so Solo erase and start can retry', () async {
    final hubDir = builtInHubDirOverride!;
    final hub = await io.start(
      timezone: 'UTC',
      debugHeldJob: true,
      debugStopGrace: const Duration(milliseconds: 200),
      debugFailForcedStop: true,
    );
    await expectLater(hub.stop().timeout(const Duration(seconds: 5)), throwsA(isA<StateError>()));

    // The failed stop is not latched into _stopped: erase retries the stop,
    // waits for the isolate to exit, and the next start works.
    await BuiltInHub.erase().timeout(const Duration(seconds: 5));
    expect(Directory(hubDir).existsSync(), isFalse);
    final again = await io.start(timezone: 'UTC').timeout(const Duration(seconds: 10));
    await again.stop().timeout(const Duration(seconds: 10));
  });

  test('SEC: Solo data folder is 0700 and secret.key is 0600 on POSIX, tightening existing permissive paths', () async {
    if (Platform.isWindows) return;
    final hubDir = builtInHubDirOverride!;
    final hub = await io.start(timezone: 'UTC');
    expect(Directory(hubDir).statSync().mode & 0x1FF, 0x1C0, reason: 'Solo data folder is 0700');
    expect(File(p.join(hubDir, 'secret.key')).statSync().mode & 0x1FF, 0x180, reason: 'secret.key is 0600');
    await hub.stop().timeout(const Duration(seconds: 10));

    await BuiltInHub.erase();
    await Directory(hubDir).create(recursive: true);
    final secret = File(p.join(hubDir, 'secret.key'))..writeAsStringSync('0123456789abcdef' * 4);
    Process.runSync('chmod', ['755', hubDir]);
    Process.runSync('chmod', ['644', secret.path]);
    final second = await io.start(timezone: 'UTC');
    expect(Directory(hubDir).statSync().mode & 0x1FF, 0x1C0, reason: 'existing data folder tightened to 0700');
    expect(secret.statSync().mode & 0x1FF, 0x180, reason: 'existing secret.key tightened to 0600');
    await second.stop().timeout(const Duration(seconds: 10));
  });
}
