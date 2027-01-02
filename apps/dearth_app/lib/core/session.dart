import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'env.dart';
import 'web_caches.dart';

/// How this device gets its data.
enum SessionMode {
  /// First run: onboarding decides.
  none,

  /// Paired with a Hub (SPEC §7.2 "Hub mode").
  hub,

  /// On its own: paired with the Hub built into this app, which runs on
  /// 127.0.0.1 while the app does (SPEC §7.2 "Solo mode").
  solo,

  /// Local demo household; nothing leaves the device.
  demo,

  /// Just the Toybox, for one kid, on this device (SPEC §7.2 "Toybox
  /// only"): no Hub, no network, no other screens.
  toybox,
}

/// Why [SessionStore.load] could not produce a usable secure token for a
/// paired session. Kept distinct from "no session" so a transient keystore
/// error cannot route a paired display to onboarding and lose local data
/// (SEC-9, SPEC §9.2).
enum SessionStorageIssue {
  /// Keystore/Keychain read or migration write failed: fail closed.
  unreadable,

  /// The pairing metadata exists but no token is stored anywhere.
  missingToken,
}

@immutable
class Session {
  const Session({
    this.mode = SessionMode.none,
    this.hubUrl,
    this.deviceId,
    this.token,
    this.role = DeviceRole.kitchen,
    this.admin = false,
    this.deviceName,
    this.storageIssue,
  });

  final SessionMode mode;
  final String? hubUrl;
  final String? deviceId;
  final String? token;
  final String role;
  final bool admin;
  final String? deviceName;

  /// Set by [SessionStore.load] when a paired session's token cannot be
  /// unlocked from secure storage; the router offers retry or an explicit
  /// erase instead of onboarding (SEC-9).
  final SessionStorageIssue? storageIssue;

  static const demoDeviceId = 'local-device';

  /// Paired with a Hub: a server, or the one built into this app.
  bool get isHub => (mode == SessionMode.hub || mode == SessionMode.solo) && hubUrl != null && token != null;
  bool get isSolo => mode == SessionMode.solo && isHub;
  bool get isDemo => mode == SessionMode.demo;
  bool get isToybox => mode == SessionMode.toybox;
  bool get isReady => isHub || isDemo || isToybox;

  /// A genuinely first-run device: no stored pairing metadata and no
  /// secure-storage failure to recover from. Forced demo startup may only
  /// replace such a session; a paired display whose token could not be read
  /// must stay on recovery and keep its local copy (SEC-9).
  bool get isFresh => mode == SessionMode.none && storageIssue == null;

  /// The `devices` row describing this device.
  String get effectiveDeviceId => deviceId ?? demoDeviceId;

  Session copyWith({
    SessionMode? mode,
    String? hubUrl,
    String? deviceId,
    String? token,
    String? role,
    bool? admin,
    String? deviceName,
    SessionStorageIssue? storageIssue,
  }) =>
      Session(
        mode: mode ?? this.mode,
        hubUrl: hubUrl ?? this.hubUrl,
        deviceId: deviceId ?? this.deviceId,
        token: token ?? this.token,
        role: role ?? this.role,
        admin: admin ?? this.admin,
        deviceName: deviceName ?? this.deviceName,
        storageIssue: storageIssue ?? this.storageIssue,
      );

  @override
  bool operator ==(Object other) =>
      other is Session &&
      other.mode == mode &&
      other.hubUrl == hubUrl &&
      other.deviceId == deviceId &&
      other.token == token &&
      other.role == role &&
      other.admin == admin &&
      other.deviceName == deviceName &&
      other.storageIssue == storageIssue;

  @override
  int get hashCode => Object.hash(mode, hubUrl, deviceId, token, role, admin, deviceName, storageIssue);
}

/// Secure token storage, injectable for tests and VM harnesses. Production
/// uses [FlutterTokenVault] and fails closed on any error (SEC-9).
abstract interface class TokenVault {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Keystore/Keychain-backed [TokenVault] via flutter_secure_storage.
class FlutterTokenVault implements TokenVault {
  const FlutterTokenVault();

  static const _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Persists the session. The device token lives in Keystore/Keychain-backed
/// storage on phones and tablets (SPEC §9.2); elsewhere it stays in the
/// app-private database (web over LAN http has no WebCrypto, and Linux
/// kiosks rarely run an unlocked keyring).
class SessionStore {
  /// [secure] false keeps the token in [db] even on a phone or frame: the
  /// perf gate's scenarios run as the same app as the household's Dearth,
  /// and the Keystore entry they'd share is that Dearth's only key to its
  /// Hub (a run once wiped it, leaving the frame unpaired).
  SessionStore(this.db, {bool? secure, TokenVault? vault})
      : _useSecure = secure ?? AppEnv.isMobileNative,
        _vault = vault ?? const FlutterTokenVault();

  final DearthDb db;
  final bool _useSecure;
  final TokenVault _vault;

  static const _tokenKey = 'dearth.device_token';

  /// Serializes writes within this store so a superseded save cannot land its
  /// metadata or token after a later reset/unlink wrote the empty session
  /// (SEC-9). Errors fail only the caller that got them; later writes run.
  Future<void> _writes = Future<void>.value();

  Future<void> _enqueueWrite(Future<void> Function() action) {
    final result = _writes.then((_) => action());
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// What [load] reads from the device's key/value store.
  static const kvKeys = ['session.mode', 'session.token', 'session.hub', 'session.device', 'session.role', 'session.admin', 'session.name'];

  /// The saved session. [kv] holds the values of [kvKeys] when the caller has
  /// already read them (startup reads all its keys at once).
  Future<Session> load({Map<String, String>? kv}) async {
    final saved = kv ?? await db.kvGetAll(kvKeys);
    final mode = SessionMode.values.firstWhere((m) => m.name == saved['session.mode'], orElse: () => SessionMode.none);
    String? token;
    SessionStorageIssue? storageIssue;
    if (mode == SessionMode.hub || mode == SessionMode.solo) {
      if (!_useSecure) {
        token = saved['session.token'];
        if (token == null) storageIssue = SessionStorageIssue.missingToken;
      } else {
        // The keystore is the source of truth on mobile: never prefer a
        // stale legacy DB token, and fail closed when the keystore cannot be
        // read (SEC-9). A token left in the DB by an older build is migrated
        // to the keystore, then deleted.
        String? secureToken;
        var secureReadable = true;
        try {
          secureToken = await _vault.read(_tokenKey);
        } on Object {
          secureReadable = false;
          storageIssue = SessionStorageIssue.unreadable;
        }
        final legacy = saved['session.token'];
        if (secureReadable) {
          if (secureToken != null) {
            token = secureToken;
          } else if (legacy != null) {
            try {
              await _vault.write(_tokenKey, legacy);
              token = legacy;
            } on Object {
              // Fail closed: never fall back to plaintext. Keep the legacy row
              // so a later launch can retry the migration.
              storageIssue = SessionStorageIssue.unreadable;
            }
          } else {
            storageIssue = SessionStorageIssue.missingToken;
          }
          // Clean up plaintext whenever a token is in the keystore, even if a
          // prior migration wrote the keystore and then failed the delete. A
          // failed cleanup must not hide the valid token; the next load retries.
          if (token != null && legacy != null) {
            try {
              await db.kvDelete('session.token');
            } on Object {
              // Retried on the next load.
            }
          }
        }
      }
    } else if (saved['session.token'] != null) {
      // A stale plaintext token with no paired session must not stay in the DB.
      try {
        await db.kvDelete('session.token');
      } on Object {
        // Retried on the next load.
      }
    }
    return Session(
      mode: mode,
      hubUrl: saved['session.hub'],
      deviceId: saved['session.device'],
      token: token,
      role: saved['session.role'] ?? DeviceRole.kitchen,
      admin: saved['session.admin'] == 'true',
      deviceName: saved['session.name'],
      storageIssue: storageIssue,
    );
  }

  Future<void> save(Session s, {bool bestEffortToken = false, bool Function()? isCurrent}) =>
      _enqueueWrite(() => _saveSerialized(s, bestEffortToken: bestEffortToken, isCurrent: isCurrent));

  Future<void> _saveSerialized(Session s, {bool bestEffortToken = false, bool Function()? isCurrent}) async {
    bool current() => isCurrent == null || isCurrent();
    if (!current()) return;
    // Snapshot the previous metadata for rollback if the keystore write fails
    // after the DB batch (SEC-9). Token-less metadata first keeps a DB failure
    // from ever pairing a new Hub URL with the old keystore token.
    final previous = _useSecure ? await db.kvGetAll(kvKeys) : const <String, String>{};
    if (!current()) return;
    final values = <String, String?>{
      'session.mode': s.mode.name,
      'session.hub': s.hubUrl,
      'session.device': s.deviceId,
      'session.role': s.role,
      'session.admin': '${s.admin}',
      'session.name': s.deviceName,
      if (!_useSecure) 'session.token': s.token,
    };
    Future<void> writeMetadata() => db.batch((b) {
          for (final k in {...values.keys, if (_useSecure) 'session.token'}) {
            final v = _useSecure && k == 'session.token' ? null : values[k];
            if (v == null) {
              b.customStatement('DELETE FROM kv_entries WHERE key = ?', [k]);
            } else {
              b.customStatement('INSERT OR REPLACE INTO kv_entries (key, value) VALUES (?, ?)', [k, v]);
            }
          }
        });
    await writeMetadata();
    if (!_useSecure) return;
    if (!current()) return;
    try {
      // Fail closed on secure-storage failure (SEC-9): a transient keystore
      // error must not silently downgrade the device token to plaintext.
      if (s.token == null) {
        await _vault.delete(_tokenKey);
      } else {
        await _vault.write(_tokenKey, s.token!);
      }
    } on Object catch (e) {
      // A superseded save must not roll metadata back over a newer reset.
      if (!current()) return;
      // A token-less session's old keystore entry is already disassociated by
      // the metadata delete above: forgetting it is best effort, and a stale
      // entry is overwritten by the next pairing. Failing here used to brick
      // reset/demo/toybox after local data was already erased (SEC-9).
      if (s.token == null) return;
      if (bestEffortToken) return; // Explicit unlink already wrote "no session".
      try {
        await db.batch((b) {
          for (final k in kvKeys) {
            final v = previous[k];
            if (v == null) {
              b.customStatement('DELETE FROM kv_entries WHERE key = ?', [k]);
            } else {
              b.customStatement('INSERT OR REPLACE INTO kv_entries (key, value) VALUES (?, ?)', [k, v]);
            }
          }
        });
      } on Object catch (rollback) {
        throw StateError('Could not store the device token securely: $e (restoring the previous session also failed: $rollback)');
      }
      throw StateError('Could not store the device token securely: $e');
    }
  }

  /// Applies local-only kv changes atomically (e.g. grown-up restore policy
  /// flags). Values map a key to its new value, or null to delete it, using
  /// the public kv helpers inside one transaction.
  Future<void> updateLocalKv(Map<String, String?> values) => db.transaction(() async {
        for (final entry in values.entries) {
          if (entry.value == null) {
            await db.kvDelete(entry.key);
          } else {
            await db.kvSet(entry.key, entry.value!);
          }
        }
      });

  /// Wipes every local table (leaving a fresh replica) and the session,
  /// including web service-worker cache storage.
  Future<void> wipe() async {
    await db.batch((b) {
      for (final t in db.allTables) {
        b.customStatement('DELETE FROM "${t.actualTableName}"');
      }
    });
    db.notifyUpdates({for (final t in db.allTables) TableUpdate.onTable(t)});
    if (_useSecure) {
      try {
        await _vault.delete(_tokenKey);
      } on Object {
        // ignore
      }
    }
    await clearWebCaches();
  }
}
