import 'package:dearth_app/core/session.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Android's keystore as the plugin's channel shows it. [refusing] lists the
/// calls that fail, the way a keystore with a broken key does.
class _Keystore {
  _Keystore() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        if (refusing.contains(call.method)) throw PlatformException(code: 'KeyStoreException');
        final args = call.arguments as Map<Object?, Object?>;
        final key = args['key'] as String?;
        switch (call.method) {
          case 'read':
            return entries[key];
          case 'write':
            entries[key!] = args['value']! as String;
          case 'delete':
            entries.remove(key);
        }
        return null;
      },
    );
  }

  final entries = <String, String>{};
  Set<String> refusing = {};
}

Session _paired(String token) => Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: token, deviceName: 'Kitchen');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DearthDb db;
  late _Keystore keystore;
  setUp(() {
    db = DearthDb(NativeDatabase.memory());
    keystore = _Keystore();
  });
  tearDown(() => db.close());

  SessionStore store() => SessionStore(db, secure: true);

  test('SPEC §9.2: the token is kept in the keystore, not in the database', () async {
    await store().save(_paired('one'));

    expect(keystore.entries.values, ['one']);
    expect(await db.kvGet('session.token'), isNull);
    expect(await store().load(), _paired('one'));
  });

  test('SEC-9: a keystore write failure fails closed instead of storing the token in plaintext', () async {
    keystore.refusing = {'write'};
    await expectLater(store().save(_paired('one')), throwsA(isA<StateError>()));
    expect(keystore.entries, isEmpty);
    expect(await db.kvGet('session.token'), isNull);
    expect((await store().load()).token, isNull, reason: 'never falls back to plaintext');
  });

  test('SEC-9: a keystore read failure fails closed and a legacy DB token is migrated once', () async {
    // A token left by an older build in the database.
    await db.kvSet('session.mode', SessionMode.hub.name);
    await db.kvSet('session.hub', 'http://hub.lan:8080');
    await db.kvSet('session.device', 'd1');
    await db.kvSet('session.token', 'legacy');
    expect((await store().load()).token, 'legacy');
    expect(keystore.entries.values, ['legacy'], reason: 'migrated to the keystore');
    expect(await db.kvGet('session.token'), isNull, reason: 'legacy copy deleted');

    keystore.refusing = {'read'};
    expect((await store().load()).token, isNull, reason: 'unreadable keystore fails closed');
  });

  test('SEC-9: the keystore token wins over a stale database token', () async {
    await store().save(_paired('old'));
    keystore.refusing = {'write'};
    await expectLater(store().save(_paired('new')), throwsA(isA<StateError>()));
    await db.kvSet('session.token', 'stale-plaintext');
    expect((await store().load()).token, 'old', reason: 'keystore is authoritative');
  });

  test('SEC-9/ARCH-13: saving writes non-token session fields in one batch and clears the legacy token', () async {
    await store().save(_paired('one'));
    expect(keystore.entries.values, ['one']);
    expect(await db.kvGet('session.token'), isNull);
    expect((await store().load()).hubUrl, 'http://hub.lan:8080');
    final updated = _paired('one').copyWith(deviceId: 'd2', token: 'two');
    await store().save(updated);
    expect((await store().load()).deviceId, 'd2');
    expect((await store().load()).token, 'two');
  });
}
