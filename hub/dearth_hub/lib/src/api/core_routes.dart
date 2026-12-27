import 'dart:convert';
import 'dart:io';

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

/// Health, pairing, sync snapshot, blobs, image proxy and geocoding.
void mountCoreRoutes(Router r, HubContext ctx) {
  r.get(
    '/api/health',
    (Request req) async => jsonOk({
      'ok': true,
      'version': hubVersion,
      'schema': kSchemaMajor,
      'uptimeS': (DateTime.now().millisecondsSinceEpoch - ctx.startedMs) ~/ 1000,
      'fake': ctx.config.fakeProviders,
      'publicUrl': ctx.config.publicUrl,
    }),
  );

  // ── Pairing (SPEC §9.2) ──────────────────────────────────────────────────
  r.post('/api/pair/start', (Request req) async {
    final who = requestCallerKey(req);
    if (ctx.auth.pairStarts.blocked(who)) throw HttpError(429, 'too_many_attempts', 'Too many pairing requests; try again in a few minutes');
    ctx.auth.pairStarts.hit(who);
    final b = await readJson(req);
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
    final b = await readJson(req);
    final status = await ctx.auth.pairingStatus(b['pairingId'] as String? ?? '', b['secret'] as String? ?? '');
    return jsonOk(status.toJson());
  });

  r.post('/api/pair/claim', (Request req) async {
    final who = requestCallerKey(req);
    if (ctx.auth.claimFailures.blocked(who)) throw HttpError(429, 'too_many_attempts', 'Too many wrong codes; try again in a few minutes');
    final b = await readJson(req);
    final status = await ctx.auth.claim((b['code'] as String? ?? '').trim(), platform: b['platform'] as String?, model: b['model'] as String?, name: b['name'] as String?);
    if (status.status != 'approved') {
      ctx.auth.claimFailures.hit(who);
      throw HttpError(404, 'invalid_code', 'That code is unknown, used or expired');
    }
    return jsonOk(status.toJson());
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
  // trusted on its own.
  r.post('/api/auth/unlock', (Request req) async {
    final device = await requireDevice(req, ctx.auth);
    final who = 'unlock:${device.deviceId}';
    if (ctx.auth.unlockFailures.blocked(who)) throw HttpError(429, 'too_many_attempts', 'Too many wrong PINs; try again in a few minutes');
    final b = await readJson(req);
    final pin = b['pin'] as String? ?? '';
    final db = ctx.kernel.db;
    final profiles = await (db.select(db.profiles)..where((p) => p.deleted.equals(false))..where((p) => p.archived.equals(false))).get();
    String? match;
    if (pin.isNotEmpty) {
      for (final p in profiles) {
        if ((p.role == ProfileRole.adult || p.role == ProfileRole.caregiver) && verifyPin(pin, p.pinHash)) {
          match = p.id;
          break;
        }
      }
    }
    if (match == null) {
      ctx.auth.unlockFailures.hit(who);
      throw HttpError(403, 'wrong_pin', 'That PIN didn’t match');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final until = now + AdultProof.ttl.inMilliseconds;
    final proof = AdultProof.sign(ctx.config.secretKey, profileId: match, deviceId: device.deviceId, untilMs: until);
    return jsonOk({'profileId': match, 'proof': proof, 'untilMs': until});
  });

  // ── Sync bootstrap (SPEC §8.4.6) ─────────────────────────────────────────
  r.get('/api/sync/snapshot', (Request req) async {
    final device = await requireDevice(req, ctx.auth);
    final snap = await ctx.kernel.snapshot(device.role);
    final body = utf8.encode(jsonEncode(snap));
    final gz = (req.headers['accept-encoding'] ?? '').contains('gzip');
    return Response.ok(gz ? gzip.encode(body) : body, headers: {'content-type': 'application/json', 'cache-control': 'no-store', if (gz) 'content-encoding': 'gzip'});
  });

  // ── Blobs (SPEC §8.4.7) ──────────────────────────────────────────────────
  r.post('/api/blobs', (Request req) async {
    // Uploads are a grown-up display action and quota'd per device (SEC-5/SEC-17).
    final device = await requireDeviceRole(req, ctx.auth, kAdultDeviceRoles, message: 'Photos and uploads are added from a grown-up display');
    try {
      ctx.uploadQuota.check(device.deviceId, device.role);
    } on StateError catch (e) {
      throw HttpError(429, 'upload_quota', e.message);
    }
    final left = ctx.uploadQuota.remaining(device.deviceId, device.role).bytes;
    final limit = left < BlobStore.maxUploadBytes ? left : BlobStore.maxUploadBytes;
    if ((req.contentLength ?? 0) > limit) throw HttpError(413, 'too_large');
    final requested = req.headers['content-type']?.split(';').first.trim() ?? 'application/octet-stream';
    final BlobEntry entry;
    try {
      entry = await ctx.blobs.putUpload(
        req.read(),
        requestedMime: requested,
        normalize: req.url.queryParameters['normalize'] == '1',
        maxBytes: limit,
      );
    } on FormatException catch (e) {
      if (e.message.contains('too large')) throw HttpError(413, 'too_large');
      throw HttpError(415, 'bad_media_type', e.message);
    }
    ctx.uploadQuota.charge(device.deviceId, entry.bytes);
    return jsonOk({'sha': entry.sha, 'mime': entry.mime, 'bytes': entry.bytes, 'width': entry.width, 'height': entry.height});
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
    return Response.ok(
      file.openRead(),
      headers: {'content-type': isVariant ? 'image/jpeg' : entry.mime, 'cache-control': 'private, max-age=31536000, immutable', 'content-length': '${file.lengthSync()}'},
    );
  });

  // ── Image proxy (kept by address) ───────────────────────────────────
  r.get('/api/img', (Request req) async {
    await requireDevice(req, ctx.auth);
    final q = req.url.queryParameters;
    final url = Uri.tryParse(q['u'] ?? '');
    if (url == null || !(url.isScheme('https') || url.isScheme('http'))) throw HttpError(400, 'bad_url');
    final entry = await ctx.blobs.fetchRemoteImage(ctx.publicFetcher, url);
    if (entry == null) return jsonError(404, 'not_found');
    final file = await ctx.blobs.variant(entry.sha, width: int.tryParse(q['w'] ?? ''), height: int.tryParse(q['h'] ?? ''), cover: q['fit'] == 'cover');
    return Response.ok(file!.openRead(), headers: {'content-type': 'image/jpeg', 'cache-control': 'private, max-age=604800', 'x-blob-sha': entry.sha});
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
