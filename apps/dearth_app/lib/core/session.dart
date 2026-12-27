import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'env.dart';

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
  });

  final SessionMode mode;
  final String? hubUrl;
  final String? deviceId;
  final String? token;
  final String role;
  final bool admin;
  final String? deviceName;

  static const demoDeviceId = 'local-device';

  /// Paired with a Hub: a server, or the one built into this app.
  bool get isHub => (mode == SessionMode.hub || mode == SessionMode.solo) && hubUrl != null && token != null;
  bool get isSolo => mode == SessionMode.solo && isHub;
  bool get isDemo => mode == SessionMode.demo;
  bool get isToybox => mode == SessionMode.toybox;
  bool get isReady => isHub || isDemo || isToybox;

  /// The `devices` row describing this device.
  String get effectiveDeviceId => deviceId ?? demoDeviceId;

  Session copyWith({SessionMode? mode, String? hubUrl, String? deviceId, String? token, String? role, bool? admin, String? deviceName}) => Session(
        mode: mode ?? this.mode,
        hubUrl: hubUrl ?? this.hubUrl,
        deviceId: deviceId ?? this.deviceId,
        token: token ?? this.token,
        role: role ?? this.role,
        admin: admin ?? this.admin,
        deviceName: deviceName ?? this.deviceName,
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
      other.deviceName == deviceName;

  @override
  int get hashCode => Object.hash(mode, hubUrl, deviceId, token, role, admin, deviceName);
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
  SessionStore(this.db, {bool? secure}) : _useSecure = secure ?? AppEnv.isMobileNative;
  final DearthDb db;

  static const _secure = FlutterSecureStorage();
  static const _tokenKey = 'dearth.device_token';

  final bool _useSecure;

  /// What [load] reads from the device's key/value store.
  static const kvKeys = ['session.mode', 'session.token', 'session.hub', 'session.device', 'session.role', 'session.admin', 'session.name'];

  /// The saved session. [kv] holds the values of [kvKeys] when the caller has
  /// already read them (startup reads all its keys at once).
  Future<Session> load({Map<String, String>? kv}) async {
    final saved = kv ?? await db.kvGetAll(kvKeys);
    final mode = SessionMode.values.firstWhere((m) => m.name == saved['session.mode'], orElse: () => SessionMode.none);
    String? token;
    if (mode == SessionMode.hub || mode == SessionMode.solo) {
      if (!_useSecure) {
        token = saved['session.token'];
      } else {
        // The keystore is the source of truth on mobile: never prefer a
        // stale legacy DB token, and fail closed when the keystore cannot be
        // read (SEC-9). A token left in the DB by an older build is migrated
        // to the keystore, then deleted.
        String? secureToken;
        var secureReadable = true;
        try {
          secureToken = await _secure.read(key: _tokenKey);
        } on Object {
          secureReadable = false;
        }
        final legacy = saved['session.token'];
        if (secureToken != null) {
          token = secureToken;
        } else if (secureReadable && legacy != null) {
          try {
            await _secure.write(key: _tokenKey, value: legacy);
            await db.kvDelete('session.token');
            token = legacy;
          } on Object {
            token = null; // fail closed: never fall back to plaintext
          }
        }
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
    );
  }

  Future<void> save(Session s) async {
    if (_useSecure) {
      // Fail closed on secure-storage failure (SEC-9): a transient keystore
      // error must not silently downgrade the device token to plaintext.
      try {
        if (s.token == null) {
          await _secure.delete(key: _tokenKey);
        } else {
          await _secure.write(key: _tokenKey, value: s.token);
        }
      } on Object catch (e) {
        throw StateError('Could not store the device token securely: $e');
      }
      await db.kvDelete('session.token');
    }
    final values = <String, String?>{
      'session.mode': s.mode.name,
      'session.hub': s.hubUrl,
      'session.device': s.deviceId,
      'session.role': s.role,
      'session.admin': '${s.admin}',
      'session.name': s.deviceName,
      if (!_useSecure) 'session.token': s.token,
    };
    // One batch (AGENTS rule 11): each kv write is a round trip to the DB
    // worker on web and isolates (ARCH-13).
    final keys = values.keys.toList();
    await db.batch((b) {
      for (final k in keys) {
        final v = values[k];
        if (v == null) {
          b.customStatement('DELETE FROM kv_entries WHERE key = ?', [k]);
        } else {
          b.customStatement('INSERT OR REPLACE INTO kv_entries (key, value) VALUES (?, ?)', [k, v]);
        }
      }
    });
  }

  /// Wipes every local table (leaving a fresh replica) and the session.
  Future<void> wipe() async {
    await db.batch((b) {
      for (final t in db.allTables) {
        b.customStatement('DELETE FROM "${t.actualTableName}"');
      }
    });
    db.notifyUpdates({for (final t in db.allTables) TableUpdate.onTable(t)});
    if (_useSecure) {
      try {
        await _secure.delete(key: _tokenKey);
      } on Object {
        // ignore
      }
    }
  }
}
