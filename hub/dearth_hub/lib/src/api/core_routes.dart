import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../blobs.dart';
import '../connections.dart';
import '../proof.dart';
import '../rate_limit.dart';
import 'context.dart';
import 'http_utils.dart';

/// Test hook for the disk-free check; production uses [Process.run] cached.
FutureOr<int?> Function(String path)? debugDiskFreeMbProbe;

/// Test hook run after a snapshot body is built and before its pending
/// role-snapshot marker records the served seq; lets tests interleave a role
/// change with snapshot completion.
FutureOr<void> Function(String deviceId)? debugSnapshotBeforeRecord;

const int _diskCacheTtlMs = 30000;
const int _lowDiskMb = 50;
final Map<String, ({int atMs, int? freeMb})> _diskFreeCache = {};
final Map<String, Future<int?>> _diskProbeInflight = {};

Future<int?> _diskFreeMb(String path) async {
  final now = DateTime.now().millisecondsSinceEpoch;
  final cached = _diskFreeCache[path];
  if (cached != null && now - cached.atMs < _diskCacheTtlMs) return cached.freeMb;
  final pending = _diskProbeInflight[path];
  if (pending != null) return pending;
  final future = _runDiskFreeProbe(path).then((mb) {
    _diskFreeCache[path] = (atMs: DateTime.now().millisecondsSinceEpoch, freeMb: mb);
    return mb;
  }).whenComplete(() {
    _diskProbeInflight.remove(path);
  });
  _diskProbeInflight[path] = future;
  return future;
}

Future<int?> _runDiskFreeProbe(String path) async {
  try {
    final probe = debugDiskFreeMbProbe;
    if (probe != null) return await probe(path);
    final df = await Process.run('df', ['-Pk', path]).timeout(const Duration(seconds: 2));
    if (df.exitCode != 0) return null;
    final lines = '${df.stdout}'.trim().split('\n');
    if (lines.length < 2) return null;
    final cols = lines.last.trim().split(RegExp(r'\s+'));
    final kb = cols.length >= 4 ? int.tryParse(cols[3]) : null;
    return kb == null ? null : kb ~/ 1024;
  } on Object {
    // Non-POSIX or df unavailable: not fatal.
    return null;
  }
}

/// Bounds concurrent PIN verification isolates (SEC-10): a burst waits its
/// turn instead of spawning unbounded CPU work on the Hub.
final _unlockGate = _Gate(2);

/// Top-level so the isolate closure captures only the PIN and candidate
/// hashes, never the request's [HubContext] (unsendable).
Future<String?> _verifyPinOffLoop(String pin, List<(String, String)> candidates) =>
    Isolate.run(() => _verifyPinSync(pin, candidates));

String? _verifyPinSync(String pin, List<(String, String)> candidates) {
  for (final (id, hash) in candidates) {
    if (verifyPin(pin, hash)) return id;
  }
  return null;
}

/// Health, pairing, sync snapshot, blobs, image proxy and geocoding.
void mountCoreRoutes(Router r, HubContext ctx) {
  r.get(
    '/api/health',
    (Request req) async {
      // Cheap, public-safe health (OPS-12): database answers, the configured
      // web app is present, and the data disk has room. Deep diagnostics and
      // job state stay behind admin auth. Disk-free is cached so unauth
      // callers cannot spawn a process per request.
      var dbOk = true;
      try {
        await ctx.kernel.db.customSelect('SELECT 1').get();
      } on Object {
        dbOk = false;
      }
      final webDir = ctx.config.webDir;
      // A missing configured web directory is API-only (the Docker image sets
      // DEARTH_WEB_DIR=/app/web even when no web build was copied); only a
      // present directory without index.html is unhealthy.
      final webOk = webDir == null || !Directory(webDir).existsSync() || File('$webDir/index.html').existsSync();
      final diskFreeMb = await _diskFreeMb(ctx.config.dataDir);
      final lowDisk = diskFreeMb != null && diskFreeMb < _lowDiskMb;
      final ok = dbOk && webOk && !lowDisk;
      return jsonOk(
        {
          'ok': ok,
          'version': hubVersion,
          'schema': kSchemaMajor,
          'checks': {'db': dbOk, 'web': webOk, 'diskFreeMb': diskFreeMb},
        },
        status: ok ? 200 : 503,
      );
    },
  );

  // ── Pairing (SPEC §9.2) ──────────────────────────────────────────────────
  r.post('/api/pair/start', (Request req) async {
    final who = requestCallerKey(req);
    if (ctx.auth.pairStarts.blocked(who)) throw HttpError(429, 'too_many_attempts', 'Too many pairing requests; try again in a few minutes');
    if (who != null) await ctx.auth.globalPairStarts.waitBackoff('*');
    if (ctx.auth.pairStarts.blocked(who)) throw HttpError(429, 'too_many_attempts', 'Too many pairing requests; try again in a few minutes');
    ctx.auth.pairStarts.reserve(who);
    if (who != null) ctx.auth.globalPairStarts.reserve('*');
    final b = await readJson(req, maxBytes: 4096);
    final (id, code, secret) = await ctx.auth.startPairing(
      name: (b['name'] as String? ?? 'Display').trim(),
      platform: b['platform'] as String?,
      model: b['model'] as String?,
      role: b['role'] as String?,
    );
    final base = ctx.config.publicUrl ?? 'http://${req.requestedUri.authority}';
    return jsonOk({'pairingId': id, 'code': code, 'secret': secret, 'approveUrl': '$base/#/pair/$code', 'expiresInS': 900});
  });

  r.post('/api/pair/status', (Request req) async {
    final who = requestCallerKey(req);
    if (ctx.auth.pairStatus.blocked(who)) throw HttpError(429, 'too_many_attempts', 'Too many pairing status checks; try again in a few minutes');
    if (who != null) await ctx.auth.globalPairStatus.waitBackoff('*');
    if (ctx.auth.pairStatus.blocked(who)) throw HttpError(429, 'too_many_attempts', 'Too many pairing status checks; try again in a few minutes');
    ctx.auth.pairStatus.reserve(who);
    if (who != null) ctx.auth.globalPairStatus.reserve('*');
    final b = await readJson(req, maxBytes: 4096);
    final status = await ctx.auth.pairingStatus(b['pairingId'] as String? ?? '', b['secret'] as String? ?? '');
    return jsonOk(status.toJson());
  });

  r.post('/api/pair/claim', (Request req) async {
    final who = requestCallerKey(req);
    if (ctx.auth.claimFailures.blocked(who)) throw HttpError(429, 'too_many_attempts', 'Too many wrong codes; try again in a few minutes');
    if (who != null) await ctx.auth.globalClaimFailures.waitBackoff('*');
    if (ctx.auth.claimFailures.blocked(who)) throw HttpError(429, 'too_many_attempts', 'Too many wrong codes; try again in a few minutes');
    // Reserve before reading/claiming: a concurrent burst cannot all pass the
    // blocked() check before a failure is recorded; an approved claim refunds
    // its own reservation so successful enrollment never consumes the failure
    // budget (SEC-10).
    final callerAttempt = ctx.auth.claimFailures.reserve(who);
    final globalAttempt = who == null ? null : ctx.auth.globalClaimFailures.reserve('*');
    var approved = false;
    try {
      final b = await readJson(req, maxBytes: 4096);
      final status = await ctx.auth.claim((b['code'] as String? ?? '').trim(), platform: b['platform'] as String?, model: b['model'] as String?, name: b['name'] as String?);
      if (status.status != 'approved') throw HttpError(404, 'invalid_code', 'That code is unknown, used or expired');
      approved = true;
      // Re-keying a returning device invalidates its old socket, and an
      // enroll/replaces role or admin change forces a fresh snapshot (SEC-15).
      final deviceId = status.deviceId;
      if (deviceId != null) await ctx.connections.refreshDevice(deviceId);
      return jsonOk(status.toJson());
    } finally {
      if (approved) {
        callerAttempt.refund();
        globalAttempt?.refund();
      }
    }
  });

  // A display that disconnects removes itself (FR-ADM-01), so the device
  // list keeps only displays that can still sync.
  r.delete('/api/devices/self', (Request req) async {
    final device = await requireDevice(req, ctx.auth);
    await ctx.auth.revoke(device.deviceId);
    await ctx.connections.disconnect(device.deviceId);
    return jsonOk({'ok': true});
  });

  // A display about to be reset asks for its way back (tool/perf_gate.sh): a
  // single-use code that re-keys this same device, so it rejoins with its
  // id, settings and role. Only the device itself can ask.
  r.post('/api/devices/self/rejoin', (Request req) async {
    final device = await requireDevice(req, ctx.auth);
    final b = await readJson(req);
    final minutes = ((b['minutes'] as num?)?.toInt() ?? 60).clamp(5, 24 * 60);
    final code = await ctx.auth.enroll(
      name: device.name,
      role: device.role,
      admin: device.admin,
      replaces: device.deviceId,
      ttl: Duration(minutes: minutes),
    );
    return jsonOk({'code': code, 'deviceId': device.deviceId, 'expiresInS': minutes * 60});
  });

  // A grown-up unlock is verified by the Hub and minted as a short-lived
  // proof bound to this device (SEC-1); the client-supplied actor is never
  // trusted on its own. PIN verification runs off the event loop so a burst
  // cannot stall sync/HTTP (SEC-10).
  r.post('/api/auth/unlock', (Request req) async {
    final device = await requireDevice(req, ctx.auth);
    final who = 'unlock:${device.deviceId}';
    if (ctx.auth.unlockFailures.blocked(who)) throw HttpError(429, 'too_many_attempts', 'Too many wrong PINs; try again in a few minutes');
    // Global backstop only delays non-local, non-admin-device attempts; local
    // Solo calls and admin-owned displays are never locked out by a botnet.
    final useGlobal = requestCallerKey(req) != null && !device.admin;
    if (useGlobal) await ctx.auth.globalUnlockFailures.waitBackoff('*');
    if (ctx.auth.unlockFailures.blocked(who)) throw HttpError(429, 'too_many_attempts', 'Too many wrong PINs; try again in a few minutes');
    // Reserve before reading/verifying: concurrent guesses cannot all pass the
    // blocked() check and spawn PBKDF2 work; a successful unlock refunds only
    // its own reservations.
    final callerAttempt = ctx.auth.unlockFailures.reserve(who);
    final globalAttempt = useGlobal ? ctx.auth.globalUnlockFailures.reserve('*') : null;
    var passed = false;
    try {
      final b = await readJson(req, maxBytes: 4096);
      final raw = b['pin'];
      if (raw is! String || !isPinFormatValid(raw)) {
        throw HttpError(400, 'bad_pin', 'Enter a $kPinMinLength to $kPinMaxLength digit PIN');
      }
      final pin = raw;
      final db = ctx.kernel.db;
      final profiles = await (db.select(db.profiles)..where((p) => p.deleted.equals(false))..where((p) => p.archived.equals(false))).get();
      final candidates = [
        for (final p in profiles)
          if ((p.role == ProfileRole.adult || p.role == ProfileRole.caregiver) && p.pinHash != null) (p.id, p.pinHash!),
      ];
      final String? match = candidates.isEmpty ? null : await _unlockGate.run(() => _verifyPinOffLoop(pin, candidates));
      if (match == null) throw HttpError(403, 'wrong_pin', 'That PIN didn’t match');
      final now = DateTime.now().millisecondsSinceEpoch;
      final ttlMs = AdultProof.ttl.inMilliseconds;
      final until = now + ttlMs;
      final proof = AdultProof.sign(ctx.config.secretKey, profileId: match, deviceId: device.deviceId, untilMs: until);
      passed = true;
      // nowMs/ttlMs let a device with a skewed wall clock translate the
      // absolute Hub deadline into its own local deadline (proof clock skew).
      return jsonOk({'profileId': match, 'proof': proof, 'untilMs': until, 'nowMs': now, 'ttlMs': ttlMs});
    } finally {
      if (passed) {
        callerAttempt.refund();
        globalAttempt?.refund();
      }
    }
  });

  // ── Sync bootstrap (SPEC §8.4.6) ─────────────────────────────────────────
  r.get('/api/sync/snapshot', (Request req) async {
    final device = await requireDevice(req, ctx.auth);
    final marker = await ctx.auth.snapshotMarker(device.deviceId);
    final snap = await ctx.kernel.snapshot(device.role);
    final seq = (snap['seq'] as num?)?.toInt() ?? 0;
    await debugSnapshotBeforeRecord?.call(device.deviceId);
    // The snapshot was built for the identity read before it. If a demotion,
    // revocation or admin change landed meanwhile, discard it instead of
    // serving the old role's tables (and PIN hashes); the new marker stays
    // pending so the client fetches the current role's snapshot next.
    final current = await ctx.auth.device(device.deviceId);
    if (current == null || current.revokedMs != null) {
      throw HttpError(401, 'unauthorized', "This device isn't paired with the Hub anymore. Pair it again from its start screen.");
    }
    if (current.role != device.role || current.admin != device.admin) {
      throw HttpError(409, 'role_changed', 'The device role changed while the snapshot was being built; sync again');
    }
    if (marker != null) {
      // Keep the marker pending until the client proves it applied the
      // snapshot (next hello with matching identity/seq, or explicit clear):
      // a dropped legacy fetch must not lose the role-change cleanup (SEC-15).
      final recorded = await ctx.auth.recordSnapshotServed(device.deviceId, role: device.role, admin: device.admin, seq: seq, expectedEpoch: marker.epoch);
      if (!recorded) {
        final latest = await ctx.auth.device(device.deviceId);
        if (latest == null || latest.revokedMs != null) {
          throw HttpError(401, 'unauthorized', "This device isn't paired with the Hub anymore. Pair it again from its start screen.");
        }
        if (latest.role != device.role || latest.admin != device.admin) {
          throw HttpError(409, 'role_changed', 'The device role changed while the snapshot was being built; sync again');
        }
        throw HttpError(409, 'snapshot_changed', 'The pending snapshot changed while it was being built; sync again');
      }
    }
    final body = utf8.encode(jsonEncode(snap));
    final gz = (req.headers['accept-encoding'] ?? '').contains('gzip');
    return Response.ok(gz ? gzip.encode(body) : body, headers: {'content-type': 'application/json', 'cache-control': 'no-store', if (gz) 'content-encoding': 'gzip'});
  });

  // ── Blobs (SPEC §8.4.7) ──────────────────────────────────────────────────
  r.post('/api/blobs', (Request req) async {
    // Uploads are a grown-up display action and quota'd per device (SEC-5/SEC-17).
    final device = await requireDeviceRole(req, ctx.auth, kAdultDeviceRoles, message: 'Photos and uploads are added from a grown-up display');
    final quota = ctx.uploadQuota;
    final rem = quota.remaining(device.deviceId, device.role);
    if (rem.bytes <= 0 || rem.files <= 0) throw HttpError(429, 'upload_quota', 'Upload quota exceeded; try again tomorrow');
    final limit = rem.bytes < BlobStore.maxUploadBytes ? rem.bytes : BlobStore.maxUploadBytes;
    final declared = req.contentLength;
    if (declared != null && declared > limit) throw HttpError(413, 'too_large');
    // Reserve atomically before streaming: concurrent uploads cannot all pass
    // the check, and an aborted/failed upload refunds its hold.
    final UploadReservation reservation;
    try {
      reservation = quota.reserve(device.deviceId, device.role, bytes: declared != null && declared > 0 ? declared : null);
    } on StateError catch (e) {
      throw HttpError(429, 'upload_quota', e.message);
    }
    var rawBytes = 0;
    final counted = req.read().map((chunk) {
      rawBytes += chunk.length;
      return chunk;
    });
    final requested = req.headers['content-type']?.split(';').first.trim() ?? 'application/octet-stream';
    try {
      final BlobEntry entry;
      try {
        entry = await ctx.blobs.putUpload(
          counted,
          requestedMime: requested,
          normalize: req.url.queryParameters['normalize'] == '1',
          maxBytes: reservation.reservedBytes,
        );
      } on FormatException catch (e) {
        if (e.message.contains('too large')) throw HttpError(413, 'too_large');
        throw HttpError(415, 'bad_media_type', e.message);
      }
      // Charge the bytes actually received (a 50 MB original normalized to
      // 200 KB still used 50 MB of upload/processing), settling the hold.
      final charged = rawBytes > entry.bytes ? rawBytes : entry.bytes;
      reservation.commit(charged);
      return jsonOk({'sha': entry.sha, 'mime': entry.mime, 'bytes': entry.bytes, 'width': entry.width, 'height': entry.height});
    } on Object {
      reservation.release();
      rethrow;
    }
  });

  // Paired devices only (a bearer header or `?t=` for image URLs): a sha
  // that leaks into a log or a screenshot mustn't open a family photo
  // forever, nor let anyone on the network make variants.
  r.get('/api/blobs/<sha|[a-f0-9]{64}>', (Request req, String sha) async {
    await requireReader(req, ctx.auth);
    final q = req.url.queryParameters;
    final entry = await ctx.blobs.entry(sha);
    if (entry == null) return jsonError(404, 'not_found');
    final file = await ctx.blobs.variant(sha, width: int.tryParse(q['w'] ?? ''), height: int.tryParse(q['h'] ?? ''), cover: q['fit'] == 'cover', blur: q['blur'] == '1');
    if (file == null) return jsonError(404, 'not_found');
    await ctx.blobs.opened(entry);
    final isVariant = file.path != ctx.blobs.fileFor(sha).path;
    final inline = isVariant || BlobStore.isInlineMime(entry.mime);
    final mime = isVariant ? 'image/jpeg' : BlobStore.safeMime(entry.mime);
    final headers = <String, String>{
      'content-type': inline ? mime : 'application/octet-stream',
      'cache-control': 'private, max-age=31536000, immutable',
      'content-length': '${file.lengthSync()}',
      // Legacy rows (or restored backups) may carry HTML/SVG MIME: never let
      // them render on the Hub origin (SEC-5).
      if (!inline) ...{
        'content-disposition': 'attachment; filename="$sha.bin"',
        'content-security-policy': "default-src 'none'; sandbox",
      },
    };
    return Response.ok(file.openRead(), headers: headers);
  });

  // ── Image proxy (kept by address) ───────────────────────────────────
  r.get('/api/img', (Request req) async {
    final device = await requireDeviceRole(req, ctx.auth, kAdultDeviceRoles, message: 'Pictures are loaded on a grown-up display');
    final q = req.url.queryParameters;
    final url = Uri.tryParse(q['u'] ?? '');
    if (url == null || !(url.isScheme('https') || url.isScheme('http'))) throw HttpError(400, 'bad_url');
    // The cache check, quota reservation and shared in-flight fetch live
    // together in BlobStore so a cache-miss race or a concurrent request
    // sharing the download can never bypass or leak a reservation.
    final BlobEntry? entry;
    try {
      entry = await ctx.blobs.fetchRemoteImage(
        ctx.publicFetcher,
        url,
        quota: ctx.uploadQuota,
        deviceId: device.deviceId,
        deviceRole: device.role,
      );
    } on StateError catch (e) {
      throw HttpError(429, 'image_quota', e.message);
    }
    if (entry == null) return jsonError(404, 'not_found');
    final file = await ctx.blobs.variant(entry.sha, width: int.tryParse(q['w'] ?? ''), height: int.tryParse(q['h'] ?? ''), cover: q['fit'] == 'cover');
    if (file == null) return jsonError(404, 'not_found');
    // Only a real derivative is JPEG; when there was no resize (or vips is
    // unavailable/failed) the original bytes are served, so keep their MIME.
    final isVariant = file.path != ctx.blobs.fileFor(entry.sha).path;
    final contentType = isVariant ? 'image/jpeg' : BlobStore.safeMime(entry.mime);
    return Response.ok(file.openRead(), headers: {'content-type': contentType, 'cache-control': 'private, max-age=604800', 'x-blob-sha': entry.sha});
  });

  // ── Geocoding for household setup ────────────────────────────────────────
  r.get('/api/geo/search', (Request req) async {
    await requireDevice(req, ctx.auth);
    final q = (req.url.queryParameters['q'] ?? '').trim();
    if (q.isEmpty) return jsonOk(<Object>[]);
    if (ctx.config.fakeProviders) {
      return jsonOk([
        {'lat': 39.71, 'lon': -104.70, 'label': 'Aurora, CO', 'timezone': 'America/Denver', 'postalCode': '80018', 'countryCode': 'US'},
      ]);
    }
    final places = <Place>[];
    if (RegExp(r'^\d{5}(-\d{4})?$').hasMatch(q)) {
      final p = await lookupPostalCode(ctx.fetcher, q.substring(0, 5));
      if (p != null) places.add(p);
    }
    final om = OpenMeteo(ctx.fetcher);
    if (places.isEmpty) places.addAll(await om.searchPlaces(q));
    final withZones = <Place>[
      for (final p in places)
        p.timezone != null
            ? p
            : Place(lat: p.lat, lon: p.lon, label: p.label, postalCode: p.postalCode, countryCode: p.countryCode, timezone: await om.timezoneFor(p.lat, p.lon).catchError((Object _) => null)),
    ];
    places
      ..clear()
      ..addAll(withZones);
    return jsonOk([
      for (final p in places) {'lat': p.lat, 'lon': p.lon, 'label': p.label, 'timezone': p.timezone, 'postalCode': p.postalCode, 'countryCode': p.countryCode},
    ]);
  });
}

/// Runs work with at most [places] concurrent callers; rest wait in order.
class _Gate {
  _Gate(int places) : _free = places;
  int _free;
  final Queue<Completer<void>> _waiting = Queue();

  Future<T> run<T>(Future<T> Function() work) async {
    if (_free > 0) {
      _free--;
    } else {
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
