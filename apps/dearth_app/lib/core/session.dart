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

  Session copyWith({SessionMode? mode, String? hubUrl, String? role, bool? admin, String? deviceName}) => Session(
        mode: mode ?? this.mode,
        hubUrl: hubUrl ?? this.hubUrl,
        deviceId: deviceId,
        token: token,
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
      // The database first: it has a token only when the last [save] couldn't
      // use the keystore, which may still give out the one before it.
      token = saved['session.token'] ?? (_useSecure ? await _readSecure() : null);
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

  Future<String?> _readSecure() async {
    try {
      return await _secure.read(key: _tokenKey);
    } on Object {
      return null;
    }
  }

  Future<void> save(Session s) async {
    Future<void> put(String k, String? v) => v == null ? db.kvDelete(k) : db.kvSet(k, v);
    await put('session.mode', s.mode.name);
    await put('session.hub', s.hubUrl);
    await put('session.device', s.deviceId);
    await put('session.role', s.role);
    await put('session.admin', '${s.admin}');
    await put('session.name', s.deviceName);
    if (_useSecure) {
      try {
        s.token == null ? await _secure.delete(key: _tokenKey) : await _secure.write(key: _tokenKey, value: s.token);
        await db.kvDelete('session.token');
        return;
      } on Object {
        // Fall through to the database when the keystore is unavailable:
        // [load] looks there first.
      }
    }
    await put('session.token', s.token);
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
