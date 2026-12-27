import 'dart:async';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show demoSeedOps;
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
      'web': ctx.config.webDir == null || File('${ctx.config.webDir}/index.html').existsSync(),
      'config': {
        'fakeProviders': ctx.config.fakeProviders,
        'jobsEnabled': ctx.config.jobsEnabled,
        'publicUrl': ctx.config.publicUrl,
        'version': hubVersion,
      },
    });
  });

  admin.post('/api/admin/jobs/<id>/run', (Request req, String id) async {
    unawaited(ctx.scheduler.runAndWait(id));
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
  admin.get('/api/admin/export', (Request req) async {
    final out = await ctx.kernel.snapshot(DeviceRole.personal);
    if (req.url.queryParameters['blobs'] == '1') {
      final shas = await referencedBlobs(ctx.kernel.db);
      final rows = await (ctx.kernel.db.select(ctx.kernel.db.blobs)..where((t) => t.sha.isIn(shas))).get();
      out['blobs'] = [for (final b in rows) {'sha': b.sha, 'mime': b.mime, 'bytes': b.bytes, 'origin': b.origin}];
    }
    return jsonOk(out);
  });

  // Moving a household in (SPEC §7.2, §8.7): its rows keep their clocks and
  // merge field by field; then the integrations look again.
  admin.post('/api/admin/import', (Request req) async {
    final body = await readJson(req, maxBytes: 128 << 20);
    final ops = await ctx.kernel.importSnapshot(body);
    for (final job in const ['weather', 'ics', 'photos', 'google-calendar', 'google-tasks']) {
      ctx.scheduler.runNow(job, delay: const Duration(seconds: 3));
    }
    return jsonOk({'ok': true, 'ops': ops});
  });

  admin.post('/api/admin/blobs/missing', (Request req) async {
    final shas = [for (final s in (await readJson(req, maxBytes: 8 << 20))['shas'] as List? ?? const []) if (s is String) s];
    final wanted = shas.toSet().toList();
    final present = <String>{};
    // One query per 500 shas instead of an N+1 round trip per blob (HUB-22).
    for (var i = 0; i < wanted.length; i += 500) {
      final chunk = wanted.sublist(i, i + 500 > wanted.length ? wanted.length : i + 500);
      for (final b in await (ctx.kernel.db.select(ctx.kernel.db.blobs)..where((t) => t.sha.isIn(chunk))).get()) {
        if (ctx.blobs.fileFor(b.sha).existsSync()) present.add(b.sha);
      }
    }
    final missing = <String>{for (final s in shas) if (!present.contains(s)) s};
    return jsonOk({'missing': [for (final s in shas) if (missing.contains(s)) s]});
  });

  // A blob from another Hub, as it was there (no re-encoding, same origin,
  // so a photo source doesn't fetch it again).
  admin.put('/api/admin/blobs/<sha|[a-f0-9]{64}>', (Request req, String sha) async {
    final bytes = await readBody(req, maxBytes: BlobStore.maxUploadBytes * 4);
    final mime = req.headers['content-type']?.split(';').first.trim() ?? 'application/octet-stream';
    final entry = await ctx.blobs.put(bytes, mime: mime, origin: req.url.queryParameters['origin']);
    if (entry.sha != sha) throw HttpError(400, 'sha_mismatch', 'The bytes don’t match $sha');
    return jsonOk({'sha': entry.sha});
  });

  admin.post('/api/admin/demo-seed', (Request req) async {
    final tz = (await ctx.integrations.household())?.timezone ?? 'America/Denver';
    final ops = await demoSeedOps(ctx.kernel.mutator, HouseholdTime.named(tz == 'UTC' ? 'America/Denver' : tz));
    await ctx.kernel.write(ops);
    return jsonOk({'ok': true, 'ops': ops.length});
  });
}
