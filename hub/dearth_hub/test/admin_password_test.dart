import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:test/test.dart';

/// Counts the slow hashes, and makes them fast.
class _CountedAuth extends HubAuth {
  _CountedAuth(super.kernel, super.config, super.vault);
  int slow = 0;

  @override
  Future<List<int>> stretch(String password, List<int> salt, int iterations) async {
    slow++;
    return crypto.sha256.convert([...salt, ...utf8.encode(password)]).bytes;
  }
}

void main() {
  test('SPEC §9.2: the right admin password is stretched once, a wrong one every time, and a new password ends the old', () async {
    final db = openHubDatabase(inMemory: true);
    addTearDown(db.close);
    final kernel = HubKernel(db);
    _CountedAuth auth(String password) =>
        _CountedAuth(kernel, HubConfig(dataDir: '', secretKey: 'a' * 64, adminPassword: password), SecretVault(db, 'a' * 64));

    final hub = auth('sunflower');
    await hub.ensureAdminPassword();
    hub.slow = 0;
    // A moving household sends it with every picture.
    for (var i = 0; i < 5; i++) {
      expect(await hub.checkAdminPassword('sunflower'), isTrue);
    }
    expect(hub.slow, 1);

    for (final guess in ['sunflowe', 'Sunflower', 'sunflowe']) {
      expect(await hub.checkAdminPassword(guess), isFalse);
    }
    expect(hub.slow, 4, reason: 'guessing stays slow');
    expect(await hub.checkAdminPassword('sunflower'), isTrue);
    expect(hub.slow, 4, reason: 'a wrong guess forgets nothing');

    // `dearth-hub reset-admin` is another process on the same database.
    await auth('marigold').ensureAdminPassword();
    expect(await hub.checkAdminPassword('sunflower'), isFalse);
    expect(await hub.checkAdminPassword('marigold'), isTrue);
  });

  test('SEC-10: malformed stored admin hashes fail closed without throwing or skipping failure accounting', () async {
    final db = openHubDatabase(inMemory: true);
    addTearDown(db.close);
    final kernel = HubKernel(db);
    final auth = _CountedAuth(kernel, HubConfig(dataDir: '', secretKey: 'a' * 64, adminPassword: 'sunflower'), SecretVault(db, 'a' * 64));
    await auth.ensureAdminPassword();
    final vault = SecretVault(db, 'a' * 64);
    for (final bad in ['nonsense', r'pbkdf2$x$y$z', r'pbkdf2$999999999$AAAA$AAAA', r'pbkdf2$10$!!!$!!!']) {
      await vault.put('admin:password', bad);
      expect(await auth.checkAdminPassword('sunflower'), isFalse, reason: bad);
    }
  });
}
