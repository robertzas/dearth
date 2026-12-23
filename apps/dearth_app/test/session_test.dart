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

  test('SPEC §9.2: a device whose keystore fails is still paired after a restart', () async {
    keystore.refusing = {'read', 'write', 'delete'};
    await store().save(_paired('one'));

    final session = await store().load();
    expect(session, _paired('one'));
    expect(session.isHub, isTrue);
  });

  test('SPEC §9.2: a new token the keystore refuses wins over the old one it still has', () async {
    await store().save(_paired('old'));
    keystore.refusing = {'write', 'delete'};
    await store().wipe();
    await store().save(_paired('new'));

    expect(keystore.entries.values, ['old']);
    expect((await store().load()).token, 'new');
  });

  test('SPEC §9.2: once the keystore works again, the token goes back to it', () async {
    keystore.refusing = {'write'};
    await store().save(_paired('one'));
    keystore.refusing = {};
    await store().save(_paired('one'));

    expect(keystore.entries.values, ['one']);
    expect(await db.kvGet('session.token'), isNull);
    expect((await store().load()).token, 'one');
  });
}
