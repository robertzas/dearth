import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/core/solo/built_in_hub.dart';
import 'package:dearth_app/core/solo/built_in_hub_io.dart' show isAddressInUseError;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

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
    expect(isAddressInUseError(const SocketException('Failed to create server socket', osError: OSError('Address already in use', 98))), isTrue);
    expect(isAddressInUseError(const SocketException('bind failed: address already in use')), isTrue);
    expect(
      isAddressInUseError(const SocketException('Failed to create server socket', osError: OSError('The shared flag to bind() needs to be `true` if binding multiple times on the same (address, port) combination.'))),
      isTrue,
      reason: 'Dart on Linux reports a taken port this way',
    );
    expect(isAddressInUseError(const SocketException('Failed to create server socket', osError: OSError('Permission denied', 13))), isFalse);
    expect(isAddressInUseError(const SocketException('Connection refused')), isFalse);
    expect(isAddressInUseError(StateError('database migration failed')), isFalse);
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
}
