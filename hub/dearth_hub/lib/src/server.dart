import 'dart:async';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

import 'api/admin_routes.dart';
import 'api/context.dart';
import 'api/core_routes.dart';
import 'api/feature_routes.dart';
import 'api/http_utils.dart';
import 'api/web_app.dart';
import 'auth.dart';
import 'backups.dart';
import 'blobs.dart';
import 'config.dart';
import 'connections.dart';
import 'home_assistant.dart';
import 'integrations.dart';
import 'jobs/basic_jobs.dart';
import 'jobs/google_job.dart';
import 'jobs/google_tasks_job.dart';
import 'jobs/photos_job.dart';
import 'jobs/scheduler.dart';
import 'jobs/update_job.dart';
import 'kernel.dart';
import 'public_client.dart';
import 'rate_limit.dart';
import 'recipes_service.dart';
import 'restore.dart';
import 'storage.dart';

final _log = Logger('hub');

/// A running Dearth Hub (SPEC §14).
class DearthHub {
  DearthHub._(this.context, this.server, this.db, this._lock);

  final HubContext context;
  final HttpServer? server;
  final DearthDb db;
  final HubLock _lock;
  Future<void>? _stopping;
  bool _released = false;

  int get port => server?.port ?? 0;
  Uri get url => Uri.parse('http://127.0.0.1:$port');

  /// [timezone] names the household's zone on first start (the Hub built
  /// into the app passes the device's; a server reads `TZ`).
  static Future<DearthHub> start(HubConfig config, {bool inMemory = false, bool listen = true, Fetcher? fetcher, bool seedDemo = false, String? timezone, HaConnect? haConnect}) async {
    // The same advisory lock restoreBackup checks: a live Hub owns its data
    // directory from before the database is opened until after it is closed.
    final lock = await HubLock.acquire(config);
    DearthDb? db;
    Fetcher? localFetcher;
    Fetcher? publicFetcher;
    Scheduler? scheduler;
    HubUpdateJob? updates;
    HomeAssistantService? homeAssistant;
    ConnectionHub? connections;
    Integrations? integrations;
    HttpServer? httpServer;
    try {
      db = openHubDatabase(path: config.dbPath, inMemory: inMemory, backupDir: config.backupDir);
      final vault = SecretVault(db, config.secretKey);
      final kernel = await HubKernel.open(db, proofKey: config.secretKey);
      final auth = HubAuth(kernel, config, vault);
      final f = fetcher ?? Fetcher(userAgent: 'Dearth Hub/$hubVersion (${config.contact})');
      localFetcher = f;
      // Tests inject one fetcher for everything (a MockClient, no DNS).
      final public = fetcher ?? Fetcher(client: PublicOnlyClient(), userAgent: f.userAgent);
      publicFetcher = public;

      await _bootstrap(kernel, seedDemo: seedDemo, timezone: timezone);
      final generated = await auth.ensureAdminPassword();
      if (generated != null) {
        _log.warning('══════════════════════════════════════════════════════════');
        _log.warning(' Admin password (shown once): $generated');
        _log.warning(' Set DEARTH_ADMIN_PASSWORD to choose your own.');
        _log.warning('══════════════════════════════════════════════════════════');
      }
      if (config.autoApprove) {
        _log.warning('DEARTH_AUTO_APPROVE is enabled (development/E2E only): new pairings are approved automatically and never get admin.');
      }

      final jobs = JobStore(db);
      final sched = Scheduler(jobs);
      scheduler = sched;
      final blobs = BlobStore(db, config.blobDir, useVips: config.useVips);
      final backups = HubBackups(db, jobs, dir: config.backupDir, copyDir: config.backupCopyDir, blobDir: config.blobDir);
      final ints = Integrations(kernel: kernel, vault: vault, config: config, fetcher: f, jobs: jobs);
      integrations = ints;
      final google = GoogleCalendarJob(ints, jobs, onTrigger: () => sched.runNow('google-calendar', delay: const Duration(seconds: 2)));
      final hubUpdates = HubUpdateJob(ints, config);
      updates = hubUpdates;
      sched
        ..register(WeatherJob(ints))
        ..register(IcsJob(ints, jobs))
        ..register(google)
        ..register(GoogleTasksJob(ints, jobs, onTrigger: () => sched.runNow('google-tasks', delay: const Duration(seconds: 2))))
        // A batch of 150 photos that all time out takes two and a half hours.
        ..register(PhotosJob(ints, blobs, jobs, config), limit: const Duration(hours: 3))
        // The first off-box copy takes every photo to the NAS.
        ..register(MaintenanceJob(kernel, blobs, backups), limit: const Duration(hours: 6))
        ..register(hubUpdates);

      // Re-run integrations when the relevant data changes on any device.
      kernel.addListener((ops, origin) {
        for (final o in ops) {
          final t = o.op.table;
          if (t == 'households' && (o.op.fields.containsKey('lat') || o.op.fields.containsKey('timezone'))) sched.runNow('weather');
          if (t == 'calendar_sources' && origin.deviceId != DeviceIdentity.hub.deviceId) sched.runNow('ics');
          if (t == 'photo_sources' && origin.deviceId != DeviceIdentity.hub.deviceId) sched.runNow('photos');
          // A new choice of when to update may mean now.
          if (t == 'settings' && o.op.rowId.endsWith(SettingKeys.hubUpdates)) sched.runNow('hub-update');
        }
      });

      final conns = ConnectionHub(kernel, auth);
      connections = conns;
      final ha = HomeAssistantService(ints, conns, connect: haConnect);
      homeAssistant = ha;
      final ctx = HubContext(
        config: config,
        kernel: kernel,
        auth: auth,
        connections: conns,
        blobs: blobs,
        backups: backups,
        integrations: ints,
        recipes: RecipeService(ints, public),
        scheduler: sched,
        jobs: jobs,
        google: google,
        updates: hubUpdates,
        fetcher: f,
        publicFetcher: public,
        vault: vault,
        homeAssistant: ha,
      );

      final router = Router()..get('/api/sync', conns.handler);
      mountCoreRoutes(router, ctx);
      mountFeatureRoutes(router, ctx);
      mountAdminRoutes(router, ctx);
      router.all('/api/<rest|.*>', (Request req) => jsonError(404, 'not_found'));

      final web = webAppHandler(config.webDir);
      final handler = const Pipeline()
          .addMiddleware(callerKeyMiddleware(config.trustedProxies))
          .addMiddleware(requestLog())
          .addMiddleware(securityHeaders(hsts: config.hasHttpsPublicUrl))
          .addMiddleware(corsMiddleware({?config.publicUrl, ...config.lanUrls}))
          .addMiddleware(compressJson())
          .addMiddleware(errorMiddleware())
          .addHandler(web == null ? router.call : Cascade().add(router.call).add(web).handler);

      if (listen) {
        httpServer = await shelf_io.serve(handler, config.host, config.port);
        httpServer.autoCompress = true;
        _log.info(
          'Dearth Hub $hubVersion listening on http://${config.host}:${httpServer.port}'
          '${config.fakeProviders ? ' (fake providers)' : ''}${config.publicUrl == null ? '' : ' — public ${config.publicUrl}'}',
        );
      }
      if (config.jobsEnabled) sched.start();
      await ha.start();
      return DearthHub._(ctx, httpServer, db, lock);
    } on Object {
      // A failed start must not leak the database, fetchers, timers or the
      // data-directory lock (Solo retries the port bind, and tests restart).
      final sched = scheduler;
      sched?.stop();
      cancelPickerPolls();
      updates?.dispose();
      try {
        await homeAssistant?.stop();
      } on Object catch (e) {
        _log.fine('Home Assistant stop during failed start: $e');
      }
      try {
        await httpServer?.close(force: true);
      } on Object catch (e) {
        _log.fine('HTTP server close during failed start: $e');
      }
      try {
        await connections?.closeAll();
      } on Object catch (e) {
        _log.fine('Connection close during failed start: $e');
      }
      await _releaseStartResources(
        scheduler: sched,
        integrations: integrations,
        db: db,
        first: localFetcher,
        second: publicFetcher,
        lock: lock,
      );
      rethrow;
    }
  }

  static Future<void> _releaseStartResources({
    required Scheduler? scheduler,
    required Integrations? integrations,
    required DearthDb? db,
    required Fetcher? first,
    required Fetcher? second,
    required HubLock lock,
  }) async {
    Future<void> release() async {
      try {
        await integrations?.flush();
      } on Object catch (e) {
        _log.warning('Flushing integration state after a failed start: $e');
      }
      _closeFetchers(first, second);
      try {
        await db?.close();
      } on Object catch (e) {
        _log.warning('Closing the Hub database after a failed start: $e');
      }
      await lock.release();
    }

    final settled = scheduler == null ? true : await scheduler.idle();
    if (settled) {
      await release();
    } else {
      _log.warning('A job is still running after a failed start; releasing its resources when it settles');
      unawaited(scheduler.idle(limit: const Duration(days: 365)).then<void>((_) async => release(), onError: (Object e, StackTrace st) {
        _log.warning('Deferred failed-start cleanup error', e, st);
      }));
    }
  }

  /// First start: household skeleton (and optional demo data).
  static Future<void> _bootstrap(HubKernel kernel, {required bool seedDemo, String? timezone}) async {
    final existing = await kernel.db.select(kernel.db.households).get();
    if (existing.isEmpty) {
      final zone = timezone ?? Platform.environment['TZ'] ?? Platform.environment['DEARTH_TIMEZONE'] ?? 'UTC';
      await kernel.write(householdDefaultOps(kernel.mutator, timezone: locationOrUtc(zone).name));
      _log.info('Bootstrapped a new household (timezone ${locationOrUtc(zone).name})');
    }
    if (seedDemo && (await kernel.db.select(kernel.db.profiles).get()).isEmpty) {
      final tz = (await kernel.db.select(kernel.db.households).getSingle()).timezone;
      await kernel.write(await demoSeedOps(kernel.mutator, HouseholdTime.named(tz == 'UTC' ? 'America/Denver' : tz)));
      _log.info('Seeded demo household');
    }
  }

  static void _closeFetchers(Fetcher? first, Fetcher? second) {
    void closeOne(Fetcher? f) {
      if (f == null) return;
      try {
        f.close();
      } on Object catch (e) {
        _log.fine('Fetcher close failed: $e');
      }
    }

    closeOne(first);
    if (second != null && !identical(first, second)) closeOne(second);
  }

  /// Stops the Hub. In-flight jobs are asked to stop cooperatively and waited
  /// for, up to [idleLimit]. If one is still running after that limit, the
  /// database, integrations and fetchers stay open until it settles: closing
  /// them underneath a writing job was the HUB-2 bug.
  Future<void> stop({Duration idleLimit = const Duration(seconds: 8)}) => _stopping ??= _stop(idleLimit);

  Future<void> _stop(Duration idleLimit) async {
    final scheduler = context.scheduler;
    scheduler.stop();
    cancelPickerPolls();
    context.updates.dispose();
    try {
      await context.homeAssistant.stop();
    } on Object catch (e) {
      _log.warning('Home Assistant stop failed: $e');
    }
    try {
      await server?.close(force: true);
    } on Object catch (e) {
      _log.warning('HTTP server close failed: $e');
    }
    try {
      await context.connections.closeAll();
    } on Object catch (e) {
      _log.warning('Closing device connections failed: $e');
    }
    final settled = await scheduler.idle(limit: idleLimit);
    if (!settled) {
      _log.warning('Jobs still running after ${idleLimit.inSeconds}s; keeping the database and fetchers open until they settle');
      unawaited(scheduler.idle(limit: const Duration(days: 365)).then<void>((_) async => _releaseResources(), onError: (Object e, StackTrace st) {
        _log.warning('Deferred Hub cleanup error', e, st);
      }));
      return;
    }
    await _releaseResources();
  }

  Future<void> _releaseResources() async {
    if (_released) return;
    _released = true;
    try {
      await context.integrations.flush();
    } on Object catch (e) {
      _log.warning('Flushing integration state failed: $e');
    }
    _closeFetchers(context.fetcher, context.publicFetcher);
    try {
      await db.close();
    } on Object catch (e) {
      _log.warning('Closing the Hub database failed: $e');
    }
    await _lock.release();
  }
}
