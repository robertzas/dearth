import 'package:dearth_app/core/session.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// VM/test containers have no Flutter binding or platform keystore. Secure
/// storage is injectable; production stays fail-closed (SEC-9).
class _Vault implements TokenVault {
  final entries = <String, String>{};
  bool failing = false;

  @override
  Future<String?> read(String key) async {
    if (failing) throw StateError('keystore unavailable');
    return entries[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (failing) throw StateError('keystore unavailable');
    entries[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failing) throw StateError('keystore unavailable');
    entries.remove(key);
  }
}

Session _paired(String token) => Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: token, deviceName: 'Kitchen');

void main() {
  test('SEC-9: an injected vault works in a plain VM test with no binding', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final vault = _Vault();
    final store = SessionStore(db, secure: true, vault: vault);
    await store.save(_paired('token'));
    expect(vault.entries.values, ['token']);
    expect(await db.kvGet('session.token'), isNull);
    expect(await store.load(), _paired('token'));

    vault.failing = true;
    await expectLater(store.save(_paired('new')), throwsA(isA<StateError>()));
    expect(await db.kvGet('session.token'), isNull, reason: 'never downgrades to plaintext');
  });

  test('SEC-9: a non-mobile (Linux kiosk) container keeps the token in its app database', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = SessionStore(db);
    await store.save(_paired('linux-token'));
    expect(await db.kvGet('session.token'), 'linux-token');
    expect(await store.load(), _paired('linux-token'));
  });

  test('SEC-9: production secure storage without a binding fails closed, never plaintext', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = SessionStore(db, secure: true);
    await expectLater(store.save(_paired('token')), throwsA(anything));
    expect(await db.kvGet('session.token'), isNull);
    expect((await store.load()).token, isNull);
  });
}
