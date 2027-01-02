import 'dart:async';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show demoSeedOps;
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../blobs.dart';
import '../connections.dart';
import '../jobs/basic_jobs.dart';
import 'admin_device_routes.dart';
import 'admin_integration_routes.dart';
import 'admin_photo_routes.dart';
import 'admin_router.dart';
import 'admin_update_routes.dart';
import 'context.dart';
import 'http_utils.dart';
import 'oauth_routes.dart';

final _log = Logger('admin');

/// Everything under `/api/admin/`, plus the OAuth callbacks and webhooks that
/// belong to it. Each area has its own file; this one keeps the Hub itself:
/// status, jobs, backups and moving a household.
void mountAdminRoutes(Router r, HubContext ctx) {
  final admin = AdminRouter(r, ctx.auth);
  _mountHubRoutes(admin, ctx);
  mountAdminUpdateRoutes(admin, ctx);
  mountAdminDeviceRoutes(admin, ctx);
  mountAdminIntegrationRoutes(admin, ctx);
  mountAdminPhotoRoutes(admin, ctx);
  mountOAuthRoutes(r, admin, ctx);
}

void _mountHubRoutes(AdminRouter admin, HubContext ctx) {
  // The Hub, its devices and jobs at a glance (FR-ADM-01).
  admin.get('/api/admin/status', (Request req) async {
    final devices = await ctx.auth.devices();
    final db = ctx.kernel.db;
    final jobs = await db.select(db.jobStates).get();
    final dbFile = File(ctx.config.dbPath);
    return jsonOk({
      'hub': {
        'version': hubVersion,
        'uptimeS': (DateTime.now().millisecondsSinceEpoch - ctx.startedMs) ~/ 1000,
        'vips': await ctx.blobs.vipsAvailable,
        'dbBytes': dbFile.existsSync() ? dbFile.lengthSync() : 0,
        'publicUrl': ctx.config.publicUrl,
        'fakeProviders': ctx.config.fakeProviders,
        'seq': await ctx.kernel.maxSeq(),
      },
      'devices': [
        for (final d in devices)
          {
            'id': d.deviceId,
            'name': d.name,
            'role': d.role,
            'admin': d.admin,
            'online': ctx.connections.isOnline(d.deviceId),
            'lastSeenMs': d.lastSeenMs,
            'telemetry': ctx.connections.telemetry[d.deviceId],
          },
      ],
      'pendingPairings': [
        for (final p in await ctx.auth.pendingPairings()) {'code': p.code, 'name': p.deviceName, 'platform': p.platform, 'requestedMs': p.requestedMs},
      ],
      'integrations': ctx.integrations.status,
      'jobs': [for (final j in jobs) {'id': j.id, 'lastRunMs': j.lastRunMs, 'lastOkMs': j.lastOkMs, 'lastError': j.lastError}],
      'spoonacularPointsUsed': ctx.integrations.spoonacularPointsUsed,
      'backups': await ctx.backups.status(),
    });
  });

  // Read-only operational gauges (OPS-8), for the diagnostics page and
  // monitoring scripts; never exposes secrets.
  admin.get('/api/admin/metrics', (Request req) async {
    final db = ctx.kernel.db;
    final jobs = await db.select(db.jobStates).get();
    final dbFile = File(ctx.config.dbPath);
    final mem = ProcessInfo.currentRss;
    final webDir = ctx.config.webDir;
    // Same API-only contract as /api/health: a configured but missing web
    // directory is healthy, while a present directory without index.html is not.
    final webOk = webDir == null || !Directory(webDir).existsSync() || File('$webDir/index.html').existsSync();
    return jsonOk({
      'uptimeS': (DateTime.now().millisecondsSinceEpoch - ctx.startedMs) ~/ 1000,
      'rssMb': mem ~/ (1 << 20),
      'db': {
        'bytes': dbFile.existsSync() ? dbFile.lengthSync() : 0,
        'seq': await ctx.kernel.maxSeq(),
        'minSeq': await ctx.kernel.minSeq(),
      },
      'sessions': {
        'online': ctx.connections.sessions.length,
        'total': ctx.connections.sessions.length,
        'telemetry': ctx.connections.telemetry,
      },
      'jobs': [for (final j in jobs) {'id': j.id, 'lastRunMs': j.lastRunMs, 'lastOkMs': j.lastOkMs, 'lastError': j.lastError}],
      'backups': await ctx.backups.status(),
      'integrations': ctx.integrations.status,
      'vips': await ctx.blobs.vipsAvailable,
      'web': webOk,
      'config': {
        'fakeProviders': ctx.config.fakeProviders,
        'jobsEnabled': ctx.config.jobsEnabled,
        'publicUrl': ctx.config.publicUrl,
        'version': hubVersion,
      },
    });
  });

  admin.post('/api/admin/jobs/<id>/run', (Request req, String id) async {
    // The trigger returns before the run ends, so it must not leave a failed
    // run future unobserved (M7).
    unawaited(ctx.scheduler.runAndWait(id).catchError((Object e, StackTrace st) {
      _log.severe('Admin trigger of job $id failed: $e', e, st);
    }));
    return jsonOk({'ok': true});
  });

  admin.post('/api/admin/backup', (Request req) async {
    final File f;
    try {
      f = await ctx.backups.manual();
    } on Object catch (e) {
      throw HttpError(500, 'backup_failed', '$e');
    }
    return jsonOk({'file': f.path, 'bytes': f.lengthSync(), 'backups': await ctx.backups.status()});
  });

  // `?blobs=1` lists the blobs the household's rows point at, for moving it
  // to another Hub (SPEC §7.2, §8.7): photos, faces, drawings, recordings.
  // The reference scan and blob rows are selected inside the snapshot's
  // transaction so the export is one consistent view of the household.
  admin.get('/api/admin/export', (Request req) async {
    final withBlobs = req.url.queryParameters['blobs'] == '1';
    final out = await ctx.kernel.snapshot(
      DeviceRole.personal,
      extend: withBlobs
          ? (snapshot) async {
              final shas = await referencedBlobs(ctx.kernel.db);
              final rows = await _selectBlobRows(ctx.kernel.db, shas.toList());
              snapshot['blobs'] = [for (final b in rows) {'sha': b.sha, 'mime': b.mime, 'bytes': b.bytes, 'origin': b.origin}];
            }
          : null,
    );
    return jsonOk(out);
  });

  // Moving a household in (SPEC §7.2, §8.7): its rows keep their clocks and
  // merge field by field; then the integrations look again. Referenced blob
  // files must exist on disk and match their content hash (OPS-2/OPS-9).
  admin.post('/api/admin/import', (Request req) async {
    final body = await readJson(req, maxBytes: 128 << 20);
    final ops = await ctx.kernel.importSnapshot(body, blobFileExists: ctx.blobs.verifyFile);
    for (final job in const ['weather', 'ics', 'photos', 'google-calendar', 'google-tasks']) {
      ctx.scheduler.runNow(job, delay: const Duration(seconds: 3));
    }
    return jsonOk({'ok': true, 'ops': ops});
  });

  admin.post('/api/admin/blobs/missing', (Request req) async {
    final shas = [for (final s in (await readJson(req, maxBytes: 8 << 20))['shas'] as List? ?? const []) if (s is String) s];
    final wanted = shas.toSet().toList();
    final present = <String>{};
    for (final b in await _selectBlobRows(ctx.kernel.db, wanted)) {
      try {
        if (await ctx.blobs.verifyFile(b.sha)) present.add(b.sha);
      } on Object {
        // An unreadable or corrupt blob is reported missing so a move can
        // re-upload it instead of leaving a broken reference.
      }
    }
    final missing = <String>{for (final s in shas) if (!present.contains(s)) s};
    return jsonOk({'missing': [for (final s in shas) if (missing.contains(s)) s]});
  });

  // A blob from another Hub, as it was there (no re-encoding, same origin,
  // so a photo source doesn't fetch it again). Streamed under the upload cap
  // and normalized to the inline MIME allowlist (SEC-5/HUB-14).
  admin.put('/api/admin/blobs/<sha|[a-f0-9]{64}>', (Request req, String sha) async {
    if ((req.contentLength ?? 0) > BlobStore.maxUploadBytes) throw HttpError(413, 'too_large');
    final mime = req.headers['content-type']?.split(';').first.trim() ?? 'application/octet-stream';
    final BlobEntry entry;
    try {
      entry = await ctx.blobs.putUpload(
        req.read(),
        requestedMime: mime,
        origin: req.url.queryParameters['origin'],
        allowNonImage: true,
        expectedSha: sha,
      );
    } on FormatException catch (e) {
      if (e.message.contains('too large')) throw HttpError(413, 'too_large');
      if (e.message.contains('sha')) throw HttpError(400, 'sha_mismatch', 'The bytes don’t match $sha');
      throw HttpError(415, 'bad_media_type', e.message);
    }
    return jsonOk({'sha': entry.sha});
  });

  admin.post('/api/admin/demo-seed', (Request req) async {
    final tz = (await ctx.integrations.household())?.timezone ?? 'America/Denver';
    final ops = await demoSeedOps(ctx.kernel.mutator, HouseholdTime.named(tz == 'UTC' ? 'America/Denver' : tz));
    await ctx.kernel.write(ops);
    return jsonOk({'ok': true, 'ops': ops.length});
  });
}

/// Selects blob rows for [shas] in 500-row chunks so households with more
/// blobs than SQLite's bind-variable limit work (HUB-22): used by both
/// `/api/admin/blobs/missing` and `/api/admin/export?blobs=1`.
Future<List<BlobEntry>> _selectBlobRows(DearthDb db, List<String> shas) async {
  final out = <BlobEntry>[];
  final unique = shas.toSet().toList();
  for (var i = 0; i < unique.length; i += 500) {
    final chunk = unique.sublist(i, i + 500 > unique.length ? unique.length : i + 500);
    out.addAll(await (db.select(db.blobs)..where((t) => t.sha.isIn(chunk))).get());
  }
  return out;
}
