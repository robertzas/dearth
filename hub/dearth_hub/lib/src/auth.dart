import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart';
import 'package:logging/logging.dart';

import 'config.dart';
import 'kernel.dart';
import 'rate_limit.dart';
import 'storage.dart';

final _log = Logger('auth');

/// Thrown when the bounded admin-password stretch queue is full (SEC-10/M7):
/// excess guesses are refused instead of spawning unbounded PBKDF2 isolates.
class AdminPasswordBusy implements Exception {
  const AdminPasswordBusy();
  @override
  String toString() => 'AdminPasswordBusy';
}

/// Runs work with at most [places] concurrent callers and at most [maxWaiting]
/// queued; callers beyond that fail with [AdminPasswordBusy] instead of
/// growing the queue without bound.
class _AdminPasswordGate {
  _AdminPasswordGate(this.places, this.maxWaiting) : _free = places;
  final int places;
  final int maxWaiting;
  int _free;
  final Queue<Completer<void>> _waiting = Queue<Completer<void>>();

  Future<T> run<T>(Future<T> Function() work) async {
    if (_free > 0) {
      _free--;
    } else {
      if (_waiting.length >= maxWaiting) throw const AdminPasswordBusy();
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    var holding = true;
    void leave() {
      if (!holding) return;
      holding = false;
      if (_waiting.isEmpty) {
        _free++;
      } else {
        _waiting.removeFirst().complete();
      }
    }

    try {
      return await work();
    } finally {
      leave();
    }
  }
}

/// Device tokens are 64 lowercase hex characters (`randomToken()`); pairing
/// secrets are 32. Validate before hashing so unauthenticated callers cannot
/// make the Hub hash attacker-sized inputs.
const int kDeviceTokenLength = 64;
const int _maxHashedInputLength = kDeviceTokenLength;
final RegExp _lowerHex = RegExp(r'^[0-9a-f]+$');

bool _isDeviceTokenFormat(String? token) => token != null && token.length == kDeviceTokenLength && _lowerHex.hasMatch(token);

String hashToken(String token) {
  if (token.isEmpty || token.length > _maxHashedInputLength) throw const FormatException('Invalid token');
  return crypto.sha256.convert(utf8.encode(token)).toString();
}

/// Pairing status as returned to a waiting device.
class PairStatus {
  const PairStatus(this.status, {this.token, this.deviceId, this.role, this.admin = false, this.name});
  final String status;
  final String? token;
  final String? deviceId;
  final String? role;
  final bool admin;

  /// The device's name on the Hub (a rejoining display keeps its own).
  final String? name;

  Map<String, Object?> toJson() => {'status': status, 'token': ?token, 'deviceId': ?deviceId, 'role': ?role, 'admin': admin, 'name': ?name};
}

/// A pending role/admin snapshot requirement stored in Hub-local kv. The
/// target role/admin and epoch make setting and clearing atomic with auth
/// changes, and [snapshotSeq] records the seq of a snapshot that was actually
/// served so a dropped legacy fetch still forces another one (SEC-15).
class SnapshotMarker {
  const SnapshotMarker({required this.epoch, this.role, this.admin, this.snapshotSeq});

  final String? role;
  final bool? admin;
  final String epoch;

  /// The Hub seq of the served snapshot; null until one was built. A legacy
  /// client proves it applied it by reconnecting with `since >= snapshotSeq`.
  final int? snapshotSeq;

  bool get hasTarget => role != null && admin != null;

  bool matches(String role, bool admin) => this.role == role && this.admin == admin;

  Map<String, Object?> toJson() => {
    'v': 2,
    'role': ?role,
    'admin': ?admin,
    'epoch': epoch,
    if (snapshotSeq != null) 'seq': snapshotSeq,
  };

  static SnapshotMarker? parse(String? raw) {
    if (raw == null) return null;
    // Pre-marker-format value from wave 3: pending, with no target/seq yet.
    if (raw == '1') return const SnapshotMarker(epoch: 'legacy');
    try {
      final v = jsonDecode(raw);
      if (v is Map<String, Object?>) {
        final role = v['role'];
        final admin = v['admin'];
        final epoch = v['epoch'];
        final seq = v['seq'];
        return SnapshotMarker(
          role: role is String ? role : null,
          admin: admin is bool ? admin : null,
          epoch: epoch is String && epoch.isNotEmpty ? epoch : 'legacy',
          snapshotSeq: seq is num ? seq.toInt() : null,
        );
      }
    } on Object {
      // Undecodable local state still forces a snapshot rather than none.
    }
    return const SnapshotMarker(epoch: 'legacy');
  }
}

/// Device tokens, the admin password and pairing (SPEC §9.2, §9.4).
class HubAuth {
  HubAuth(this.kernel, this.config, this.vault);

  final HubKernel kernel;
  final HubConfig config;
  final SecretVault vault;
  DearthDb get db => kernel.db;

  /// Wrong admin passwords, unknown pairing codes and pairing requests per
  /// caller (from the 2026-10-11 review, fixed).
  final adminFailures = RateLimiter(10, const Duration(minutes: 10));
  final claimFailures = RateLimiter(20, const Duration(minutes: 10));
  final pairStarts = RateLimiter(20, const Duration(minutes: 10));
  final pairStatus = RateLimiter(600, const Duration(minutes: 10));
  final unlockFailures = RateLimiter(10, const Duration(minutes: 5));

  /// Global account-level throttles: a botnet or many addresses behind one NAT
  /// cannot guess indefinitely (SEC-8). They are non-rejecting backstops:
  /// exceeding them adds a bounded async delay to non-local attempts instead
  /// of hard-blocking the household's pairing/admin auth or loopback scripts.
  final globalAdminFailures = RateLimiter(200, const Duration(minutes: 10));
  final globalClaimFailures = RateLimiter(300, const Duration(minutes: 10));
  final globalPairStarts = RateLimiter(400, const Duration(minutes: 10));
  final globalPairStatus = RateLimiter(4000, const Duration(minutes: 10));
  final globalUnlockFailures = RateLimiter(200, const Duration(minutes: 5));

  /// Local owner recovery path: clears every per-caller and global bucket so
  /// a locked-out household can recover without restarting the Hub. Exposed
  /// as `POST /api/admin/rate-limit/reset`; from loopback, for example:
  /// `curl -X POST -H "x-dearth-admin: $PASSWORD" http://127.0.0.1:8080/api/admin/rate-limit/reset`.
  /// Loopback admin authentication is itself exempt from every bucket.
  void resetRateLimits() {
    for (final limiter in [
      adminFailures,
      claimFailures,
      pairStarts,
      pairStatus,
      unlockFailures,
      globalAdminFailures,
      globalClaimFailures,
      globalPairStarts,
      globalPairStatus,
      globalUnlockFailures,
    ]) {
      limiter.reset();
    }
  }

  static const _adminSecret = 'admin:password';
  static const _snapshotRequiredPrefix = 'sync.snapshotRequired:';
  static const pairingTtl = Duration(minutes: 15);
  static const enrollTtl = Duration(minutes: 30);

  /// Bounds on device-provided pairing/enrollment metadata (kept before the
  /// value is stored or logged; oversized input is refused with 400).
  static const int maxDeviceNameLength = 80;
  static const int maxPlatformLength = 48;
  static const int maxModelLength = 64;
  static const int maxOrientationLength = 24;
  static const int maxPairingIdLength = 64;
  static const int maxPairSecretLength = 64;
  static const int maxPairCodeLength = 32;

  static String _checkText(String value, String field, int max) {
    if (value.length > max) throw FormatException('$field is too long (max $max characters)');
    return value;
  }

  static String _logText(String value, [int max = 80]) {
    final oneLine = value.replaceAll(RegExp(r'[\x00-\x1f\x7f]+'), ' ').trim();
    return oneLine.length <= max ? oneLine : '${oneLine.substring(0, max)}…';
  }

  // ─────────────────────────────── Admin ───────────────────────────────────

  /// Ensures an admin password exists. Returns a newly generated one (to be
  /// printed once) or null. Fails closed when the stored hash exists but
  /// cannot be opened with this key: a wrong/rotated DEARTH_SECRET_KEY must
  /// never look like "no password yet" and overwrite it (HUB-05).
  Future<String?> ensureAdminPassword() async {
    final String? stored;
    try {
      stored = await vault.getStrict(_adminSecret);
    } on SecretDecryptException catch (e) {
      if (config.allowUnreadableSecrets) {
        _log.severe('${e.toString()}; leaving the admin password untouched. Restore the original DEARTH_SECRET_KEY to use admin login.');
        return null;
      }
      throw StateError(
        'The stored admin password cannot be decrypted with this key (${e.reason}). '
        'Wrong DEARTH_SECRET_KEY: restore the original key instead of overwriting the admin password.',
      );
    }
    final configured = config.adminPassword;
    if (configured != null) {
      // Don't rewrite (and re-stretch) the hash when the password is unchanged.
      if (stored != null && await _verifyStored(stored, configured)) return null;
      await vault.put(_adminSecret, await _hashPassword(configured));
      return null;
    }
    if (stored != null) return null;
    final generated = randomCode(12);
    await vault.put(_adminSecret, await _hashPassword(generated));
    return generated;
  }

  /// The password that was right last time, as a keyed hash, with the stored
  /// secret it was right for: scripts and a moving household send it with every
  /// request, and stretching it costs 0.6 s of CPU. In memory only, under a key
  /// this process made up, and never for a wrong password: guesses stay slow.
  ({String stored, List<int> mac})? _lastRight;
  final _memoryKey = crypto.Hmac(crypto.sha256, _randomBytes(32));
  static const _iterations = 120000;
  static const _maxStoredIterations = 500000;

  /// Bounds concurrent PBKDF2 stretches (SEC-10/M7), like the PIN unlock gate:
  /// at most two run at once, at most [_maxAdminPasswordWaiters] wait in
  /// order, and the rest are refused with [AdminPasswordBusy]. Cached right
  /// passwords still return before this gate; a wrong one is always stretched.
  static const _maxAdminPasswordWaiters = 8;
  final _adminPasswordGate = _AdminPasswordGate(2, _maxAdminPasswordWaiters);

  Future<List<int>> _stretchLimited(String password, List<int> salt, int iterations) => _adminPasswordGate.run(() => stretch(password, salt, iterations));

  Future<bool> checkAdminPassword(String password) async {
    final stored = await vault.get(_adminSecret);
    if (stored == null) return false;
    final mac = _memoryKey.convert(utf8.encode(password)).bytes;
    if (_lastRight case final last? when last.stored == stored && _constantTimeEquals(last.mac, mac)) return true;
    if (!await _verifyStored(stored, password)) return false;
    _lastRight = (stored: stored, mac: mac);
    return true;
  }

  /// True when [stored] encodes [password]. Malformed or tampered records are
  /// treated as a wrong password, never as an exception (SEC-10): an attacker
  /// must not turn a corrupt hash into a 500 before failure accounting.
  Future<bool> _verifyStored(String stored, String password) async {
    final parts = stored.split(r'$');
    if (parts.length != 4 || parts[0] != 'pbkdf2') return false;
    final iterations = int.tryParse(parts[1]);
    if (iterations == null || iterations < 1 || iterations > _maxStoredIterations) return false;
    final List<int> salt;
    final List<int> expected;
    try {
      salt = base64.decode(parts[2]);
      expected = base64.decode(parts[3]);
    } on FormatException {
      return false;
    }
    if (salt.length < 8 || expected.length < 16) return false;
    try {
      return _constantTimeEquals(await _stretchLimited(password, salt, iterations), expected);
    } on AdminPasswordBusy {
      rethrow;
    } on Object {
      return false;
    }
  }

  Future<String> _hashPassword(String password) async {
    final salt = _randomBytes(16);
    final hash = await _stretchLimited(password, salt, _iterations);
    return 'pbkdf2\$$_iterations\$${base64.encode(salt)}\$${base64.encode(hash)}';
  }

  static List<int> _randomBytes(int n) {
    final random = Random.secure();
    return List<int>.generate(n, (_) => random.nextInt(256));
  }

  /// PBKDF2, slow on purpose and off the event loop (SEC-8): one admin
  /// password check must not stall sync and the web app for half a second.
  /// Tests override this to count calls and keep them fast.
  Future<List<int>> stretch(String password, List<int> salt, int iterations) => Isolate.run(() => _pbkdf2(utf8.encode(password), salt, iterations));

  static Future<List<int>> _pbkdf2(List<int> password, List<int> salt, int iterations) async {
    final key = await Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: iterations, bits: 256).deriveKey(secretKey: SecretKey(password), nonce: salt);
    return key.extractBytes();
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  // ─────────────────────────────── Devices ─────────────────────────────────

  Future<DeviceIdentity?> deviceForToken(String? token) async {
    if (!_isDeviceTokenFormat(token)) return null;
    final row = await (db.select(db.deviceAuths)..where((t) => t.tokenHash.equals(hashToken(token!)))).getSingleOrNull();
    if (row == null || row.revokedMs != null) return null;
    return DeviceIdentity(deviceId: row.deviceId, role: row.role, admin: row.admin, name: row.name);
  }

  Future<void> touch(String deviceId) => (db.update(db.deviceAuths)..where((t) => t.deviceId.equals(deviceId))).write(DeviceAuthsCompanion(lastSeenMs: Value(DateTime.now().millisecondsSinceEpoch)));

  Future<void> revoke(String deviceId) async {
    await (db.update(db.deviceAuths)..where((t) => t.deviceId.equals(deviceId))).write(DeviceAuthsCompanion(revokedMs: Value(DateTime.now().millisecondsSinceEpoch)));
    await db.kvDelete(_snapshotRequiredKey(deviceId));
    await kernel.delete('devices', deviceId);
  }

  static String _snapshotRequiredKey(String deviceId) => '$_snapshotRequiredPrefix$deviceId';

  Future<void> _writeSnapshotMarker(String deviceId, {required String role, required bool admin, required String epoch, int? snapshotSeq}) =>
      db.kvSet(_snapshotRequiredKey(deviceId), jsonEncode(SnapshotMarker(epoch: epoch, role: role, admin: admin, snapshotSeq: snapshotSeq).toJson()));

  /// The pending role-snapshot marker for [deviceId], if any.
  Future<SnapshotMarker?> snapshotMarker(String deviceId) async => SnapshotMarker.parse(await db.kvGet(_snapshotRequiredKey(deviceId)));

  /// Whether [deviceId] must receive a fresh snapshot on its next hello: a
  /// role/admin or enrollment change while it may be offline (SEC-15). Stored
  /// in Hub-local kv so a Hub restart does not lose the marker.
  Future<bool> snapshotRequired(String deviceId) async => await db.kvGet(_snapshotRequiredKey(deviceId)) != null;

  Future<void> markSnapshotRequired(String deviceId) async {
    await db.transaction(() async {
      final row = await device(deviceId);
      if (row == null || row.revokedMs != null) return;
      await _writeSnapshotMarker(deviceId, role: row.role, admin: row.admin, epoch: newId());
    });
  }

  /// Ensures a pending marker exists for the auth row's [role]/[admin], but
  /// keeps an already-matching marker's epoch and served-snapshot progress.
  /// Used by the reconnect path right after a role change already marked it.
  Future<void> ensureSnapshotRequired(String deviceId, {required String role, required bool admin}) async {
    await db.transaction(() async {
      final row = await device(deviceId);
      if (row == null || row.revokedMs != null) return;
      // A newer concurrent role change owns its own marker.
      if (row.role != role || row.admin != admin) return;
      final current = SnapshotMarker.parse(await db.kvGet(_snapshotRequiredKey(deviceId)));
      if (current != null && current.role == role && current.admin == admin) return;
      await _writeSnapshotMarker(deviceId, role: role, admin: admin, epoch: newId());
    });
  }

  /// Clears the pending snapshot marker. When [role]/[admin] are given the
  /// clear is skipped if auth's current identity no longer matches, and [epoch]
  /// pins the clear to the marker that was inspected (a concurrent role change
  /// must keep its new marker). Returns whether a marker was removed.
  Future<bool> clearSnapshotRequired(String deviceId, {String? role, bool? admin, String? epoch}) async {
    return db.transaction(() async {
      final raw = await db.kvGet(_snapshotRequiredKey(deviceId));
      if (raw == null) return false;
      final marker = SnapshotMarker.parse(raw);
      final row = await device(deviceId);
      if (role != null || admin != null) {
        if (row == null || (role != null && row.role != role) || (admin != null && row.admin != admin)) return false;
      }
      if (marker != null && marker.hasTarget && row != null && !marker.matches(row.role, row.admin)) return false;
      if (epoch != null && marker?.epoch != epoch) return false;
      await db.kvDelete(_snapshotRequiredKey(deviceId));
      return true;
    });
  }

  /// Records that a snapshot of [seq] was built for [deviceId]'s current
  /// [role]/[admin]. The marker is kept until the device proves it applied the
  /// snapshot (next hello with matching identity or `since >= snapshotSeq`, or
  /// an explicit clear) so a dropped response still forces another snapshot.
  /// [expectedEpoch] guards against overwriting a concurrent role-change marker.
  /// Returns whether the marker was updated for the still-current identity.
  Future<bool> recordSnapshotServed(String deviceId, {required String role, required bool admin, required int seq, required String expectedEpoch}) async {
    return db.transaction(() async {
      final row = await device(deviceId);
      if (row == null || row.revokedMs != null || row.role != role || row.admin != admin) return false;
      final marker = SnapshotMarker.parse(await db.kvGet(_snapshotRequiredKey(deviceId)));
      if (marker == null || marker.epoch != expectedEpoch) return false;
      if (marker.role != null && marker.role != row.role) return false;
      if (marker.admin != null && marker.admin != row.admin) return false;
      await _writeSnapshotMarker(deviceId, role: row.role, admin: row.admin, epoch: marker.epoch, snapshotSeq: seq);
      return true;
    });
  }

  /// Updates role/admin for an existing device token. Returns false (and
  /// writes nothing, including the synced `devices` row) when the auth row is
  /// unknown. The auth update, synced row and pending snapshot marker commit in
  /// one transaction so a crash/concurrent snapshot cannot lose the marker.
  Future<bool> setDeviceRole(String deviceId, {String? role, bool? admin, String? ownerProfileId, bool setOwner = false}) async {
    if (role != null && !DeviceRole.isAssignable(role)) {
      throw const FormatException('Unknown or unassignable device role');
    }
    if (setOwner && ownerProfileId != null) {
      final profile = await (db.select(db.profiles)..where((t) => t.id.equals(ownerProfileId))).getSingleOrNull();
      if (profile == null || profile.deleted || profile.archived || profile.role != ProfileRole.child) {
        throw const FormatException('Unknown or inactive child profile');
      }
    }
    final out = <SeqOp>[];
    final changed = await db.transaction(() async {
      final before = await device(deviceId);
      // A revoked row is an audit tombstone for an id that can never pair or
      // sync again (claim/_resolve refuse it), so role changes are a no-op.
      if (before == null || before.revokedMs != null) return false;
      final nextRole = role ?? before.role;
      final nextAdmin = admin ?? before.admin;
      await (db.update(
        db.deviceAuths,
      )..where((t) => t.deviceId.equals(deviceId))).write(DeviceAuthsCompanion(role: role == null ? const Value.absent() : Value(role), admin: admin == null ? const Value.absent() : Value(admin)));
      final deviceFields = <String, Object?>{};
      if (role != null) deviceFields['role'] = role;
      if (setOwner) deviceFields['owner_profile_id'] = ownerProfileId;
      if (deviceFields.isNotEmpty) out.addAll(await kernel.upsertWithin('devices', deviceId, deviceFields));
      if (nextRole != before.role || nextAdmin != before.admin) {
        await _writeSnapshotMarker(deviceId, role: nextRole, admin: nextAdmin, epoch: newId());
      }
      return true;
    });
    // Listeners hear the role change only after the outer transaction (auth
    // row, synced devices row and marker) committed; a rollback emits nothing
    // (HUB-06).
    kernel.emitAfterCommit(out);
    return changed;
  }

  Future<List<DeviceAuth>> devices() => (db.select(db.deviceAuths)..where((t) => t.revokedMs.isNull())).get();

  Future<DeviceAuth?> device(String deviceId) => (db.select(db.deviceAuths)..where((t) => t.deviceId.equals(deviceId))).getSingleOrNull();

  // ─────────────────────────────── Pairing ─────────────────────────────────

  /// A device asks to pair. Returns (pairingId, code, secret).
  Future<(String, String, String)> startPairing({required String name, String? platform, String? model, String? role}) async {
    if (role != null && !DeviceRole.isAssignable(role)) {
      throw const FormatException('Unknown or unassignable device role');
    }
    _checkText(name, 'Device name', maxDeviceNameLength);
    if (platform != null) _checkText(platform, 'Platform', maxPlatformLength);
    if (model != null) _checkText(model, 'Model', maxModelLength);
    final id = newId();
    final code = await _freshCode(6);
    final secret = randomToken(bytes: 16);
    final now = DateTime.now().millisecondsSinceEpoch;
    final auto = config.autoApprove;
    await db
        .into(db.pairings)
        .insert(
          PairingsCompanion.insert(
            id: id,
            code: code,
            secretHash: Value(hashToken(secret)),
            deviceName: Value(name.isEmpty ? 'Display' : name),
            platform: Value(platform),
            model: Value(model),
            role: Value(role ?? DeviceRole.kitchen),
            status: Value(auto ? 'approved' : 'pending'),
            // Auto-approve is a development/E2E convenience for unauthenticated
            // LAN callers: it must never mint an admin device (SEC-4).
            admin: const Value(false),
            requestedMs: now,
            expiresMs: now + pairingTtl.inMilliseconds,
          ),
        );
    // Never log the code: log access is enough to redeem a pending pairing.
    final loggedName = _logText(name.isEmpty ? 'Display' : name);
    final loggedPlatform = _logText(platform ?? 'unknown', maxPlatformLength);
    _log.info('Pairing requested by "$loggedName" ($loggedPlatform)${auto ? ' (auto-approved)' : ''}');
    return (id, code, secret);
  }

  Future<String> _freshCode(int length) async {
    for (var i = 0; i < 8; i++) {
      final code = randomCode(length);
      final now = DateTime.now().millisecondsSinceEpoch;
      final clash = await (db.select(db.pairings)..where((t) => t.code.equals(code) & t.status.isIn(const ['pending', 'approved']) & t.expiresMs.isBiggerThanValue(now))).get();
      if (clash.isEmpty) return code;
    }
    return randomCode(length + 2);
  }

  /// Admin approves a pending code.
  Future<bool> approve(String code, {String? role, bool? admin, String? name, String? orientation}) async {
    if (role != null && !DeviceRole.isAssignable(role)) {
      throw const FormatException('Unknown or unassignable device role');
    }
    if (code.isEmpty || code.length > maxPairCodeLength) return false;
    if (name != null) _checkText(name, 'Device name', maxDeviceNameLength);
    if (orientation != null) _checkText(orientation, 'Orientation', maxOrientationLength);
    final p = await _pending(code);
    if (p == null) return false;
    final changed = await (db.update(db.pairings)..where((t) => t.id.equals(p.id) & t.status.equals('pending'))).write(
      PairingsCompanion(
        status: const Value('approved'),
        role: role == null ? const Value.absent() : Value(role),
        admin: admin == null ? const Value.absent() : Value(admin),
        deviceName: name == null ? const Value.absent() : Value(name),
        orientation: orientation == null ? const Value.absent() : Value(orientation),
      ),
    );
    return changed > 0;
  }

  /// Pre-approved enrollment code for unattended provisioning (tool scripts).
  /// With [replaces], the code brings that device back under its own id (a
  /// display that was reset, `tool/perf_gate.sh`): the claim gives it a new
  /// token and keeps its row, settings and all.
  Future<String> enroll({required String name, String role = DeviceRole.kitchen, bool admin = false, String? orientation, String? replaces, Duration ttl = enrollTtl}) async {
    if (!DeviceRole.isAssignable(role)) {
      throw const FormatException('Unknown or unassignable device role');
    }
    _checkText(name, 'Device name', maxDeviceNameLength);
    if (orientation != null) _checkText(orientation, 'Orientation', maxOrientationLength);
    if (replaces != null) _checkText(replaces, 'Device id', maxPairingIdLength);
    final code = await _freshCode(8);
    final now = DateTime.now().millisecondsSinceEpoch;
    await db
        .into(db.pairings)
        .insert(
          PairingsCompanion.insert(
            id: newId(),
            code: code,
            deviceName: Value(name),
            role: Value(role),
            admin: Value(admin),
            orientation: Value(orientation),
            deviceId: Value(replaces),
            status: const Value('approved'),
            requestedMs: now,
            expiresMs: now + ttl.inMilliseconds,
          ),
        );
    return code;
  }

  /// Device polls its pairing. Issues the token exactly once when approved.
  Future<PairStatus> pairingStatus(String pairingId, String secret) async {
    if (pairingId.isEmpty ||
        pairingId.length > maxPairingIdLength ||
        secret.isEmpty ||
        secret.length > maxPairSecretLength) {
      return const PairStatus('unknown');
    }
    final p = await (db.select(db.pairings)..where((t) => t.id.equals(pairingId))).getSingleOrNull();
    if (p == null || p.secretHash == null || !_constantTimeEquals(utf8.encode(p.secretHash!), utf8.encode(hashToken(secret)))) return const PairStatus('unknown');
    return _resolve(p);
  }

  /// Device redeems an enrollment code (no polling secret involved).
  Future<PairStatus> claim(String code, {String? platform, String? model, String? name}) async {
    final trimmed = code.trim();
    if (trimmed.isEmpty || trimmed.length > maxPairCodeLength) return const PairStatus('unknown');
    if (platform != null) _checkText(platform, 'Platform', maxPlatformLength);
    if (model != null) _checkText(model, 'Model', maxModelLength);
    if (name != null) _checkText(name, 'Device name', maxDeviceNameLength);
    final now = DateTime.now().millisecondsSinceEpoch;
    // Only active enrollment rows (no polling secret) are claimable; a unique
    // active code prevents getSingleOrNull throwing on legacy duplicates.
    final rows =
        await (db.select(db.pairings)
              ..where((t) => t.code.equals(trimmed.toUpperCase()) & t.secretHash.isNull() & t.expiresMs.isBiggerThanValue(now))
              ..orderBy([(t) => OrderingTerm.desc(t.requestedMs)]))
            .get();
    if (rows.isEmpty) return const PairStatus('unknown');
    final p = rows.first;
    if (platform != null || model != null || name != null) {
      await (db.update(db.pairings)..where((t) => t.id.equals(p.id) & t.status.isIn(const ['pending', 'approved']))).write(
        PairingsCompanion(platform: Value(platform ?? p.platform), model: Value(model ?? p.model), deviceName: Value(name ?? p.deviceName)),
      );
    }
    final fresh = await (db.select(db.pairings)..where((t) => t.id.equals(p.id))).getSingle();
    return _resolve(fresh);
  }

  Future<PairStatus> _resolve(Pairing p) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (p.status == 'claimed') return const PairStatus('claimed');
    if (p.expiresMs < now) return const PairStatus('expired');
    if (p.status != 'approved') return const PairStatus('pending');
    final deviceId = p.deviceId != null ? p.deviceId! : newId();
    final returning = p.deviceId == null ? null : await device(deviceId);
    // Removed from the Hub since the code was made: it stays removed.
    if (p.deviceId != null && (returning == null || returning.revokedMs != null)) return const PairStatus('expired');
    final token = randomToken();
    final result = await db.transaction<PairStatus>(() async {
      // Atomically claim: only the first concurrent poll/claim (status
      // approved → claimed) may mint a token. Affected rows are checked before
      // inserting an auth row, so two polls can never issue two tokens or
      // invalidate the one just returned (HUB-4/SEC-7).
      final won = await (db.update(db.pairings)..where((t) => t.id.equals(p.id) & t.status.equals('approved'))).write(PairingsCompanion(status: const Value('claimed'), deviceId: Value(deviceId)));
      if (won == 0) return const PairStatus('claimed');
      if (returning != null) {
        final current = await device(deviceId);
        final roleChanged = current != null && (current.role != p.role || current.admin != p.admin);
        // The old token stops working: the device's only key is the new one.
        await (db.update(
          db.deviceAuths,
        )..where((t) => t.deviceId.equals(deviceId))).write(DeviceAuthsCompanion(tokenHash: Value(hashToken(token)), name: Value(p.deviceName), role: Value(p.role), admin: Value(p.admin)));
        // Mark the role-snapshot requirement in the same transaction as the
        // auth change so neither a crash nor a concurrent snapshot loses it.
        if (roleChanged) await _writeSnapshotMarker(deviceId, role: p.role, admin: p.admin, epoch: newId());
      } else {
        await db
            .into(db.deviceAuths)
            .insert(DeviceAuthsCompanion.insert(deviceId: deviceId, tokenHash: hashToken(token), name: Value(p.deviceName), role: Value(p.role), admin: Value(p.admin), createdMs: now));
      }
      return PairStatus('approved', token: token, deviceId: deviceId, role: p.role, admin: p.admin, name: p.deviceName);
    });
    if (result.status != 'approved') return result;
    // A returning display keeps its row (orientation, size, its settings),
    // while an authoritative identity change (enrolled role/name) must reach
    // the synced devices row too so the app's ACLs follow the new role.
    await kernel.upsert('devices', deviceId, {
      if (returning == null) ...{'name': p.deviceName, 'role': p.role, 'orientation': p.orientation ?? 'auto'} else ...{
        if (returning.name != p.deviceName) 'name': p.deviceName,
        if (returning.role != p.role) 'role': p.role,
        if (p.orientation != null && p.orientation != 'auto') 'orientation': p.orientation,
      },
      'platform': p.platform,
      'model': p.model,
    });
    _log.info('Device "${_logText(p.deviceName)}" ${returning == null ? 'paired' : 'rejoined'} as ${p.role}${p.admin ? ' (admin)' : ''}');
    return result;
  }

  Future<Pairing?> _pending(String code) async {
    if (code.isEmpty || code.length > maxPairCodeLength) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    final rows =
        await (db.select(db.pairings)
              ..where((t) => t.code.equals(code.toUpperCase()) & t.status.equals('pending') & t.expiresMs.isBiggerThanValue(now))
              ..orderBy([(t) => OrderingTerm.desc(t.requestedMs)]))
            .get();
    return rows.firstOrNull;
  }

  Future<List<Pairing>> pendingPairings() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    return (db.select(db.pairings)..where((t) => t.status.equals('pending') & t.expiresMs.isBiggerThanValue(now))).get();
  }
}
