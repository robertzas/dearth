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
  DearthHub._(this.context, this.server, this.db, this._lock, this._requests);

  final HubContext context;
  final HttpServer? server;
  final DearthDb db;
  final HubLock _lock;
  final _RequestTracker _requests;
  Future<void>? _stopping;
  bool _released = false;

  int get port => server?.port ?? 0;
  Uri get url => Uri.parse('http://127.0.0.1:$port');

  /// In-flight HTTP handlers and response streams; shutdown drains these
  /// before closing the database, integrations and fetchers (HUB-2).
  int get activeRequests => _requests.active + _requests.responses;

  /// [timezone] names the household's zone on first start (the Hub built
  /// into the app passes the device's; a server reads `TZ`).
  static Future<DearthHub> start(HubConfig config, {bool inMemory = false, bool listen = true, Fetcher? fetcher, bool seedDemo = false, String? timezone, HaConnect? haConnect, bool debugHeldJob = false}) async {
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
      final requests = _RequestTracker();
      final handler = const Pipeline()
          .addMiddleware(requests.middleware)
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
      if (debugHeldJob) {
        final held = _DebugHeldJob(config.dataDir);
        sched.register(held);
        sched.runNow(held.id, delay: Duration.zero);
        await held.started;
      }
      return DearthHub._(ctx, httpServer, db, lock, requests);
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

    if (scheduler != null) {
      final settled = await scheduler.idle();
      if (!settled) {
        _log.warning('A job is still running after a failed start; waiting for it to settle before releasing resources');
        await scheduler.waitIdle();
      }
    }
    await release();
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
  /// for until they settle, then the database, integrations, fetchers and
  /// data-directory lock are released before this future completes (HUB-2).
  /// [idleLimit] only controls when a warning is logged; stalled HTTP request
  /// bodies are force-closed after [idleLimit] plus [forceGrace] so a client
  /// that trickles a body can never pin shutdown forever. Callers may exit or
  /// wipe the data directory immediately afterwards.
  Future<void> stop({Duration idleLimit = const Duration(seconds: 8), Duration forceGrace = const Duration(seconds: 2)}) => _stopping ??= _stop(idleLimit, forceGrace);

  Future<void> _stop(Duration idleLimit, Duration forceGrace) async {
    final scheduler = context.scheduler;
    scheduler.stop();
    cancelPickerPolls();
    context.updates.dispose();
    // Stop accepting new work at once, but let requests already inside a
    // handler (imports, exports, backups, uploads) finish before the database
    // and fetchers go away (HUB-2).
    _requests.beginDrain();
    final stoppingServer = _closeServer(server, force: false);
    try {
      await context.homeAssistant.stop();
    } on Object catch (e) {
      _log.warning('Home Assistant stop failed: $e');
    }
    await stoppingServer;
    try {
      await context.connections.closeAll();
    } on Object catch (e) {
      _log.warning('Closing device connections failed: $e');
    }
    await Future.wait([
      _drainRequests(_requests, idleLimit, forceGrace: forceGrace, forceClose: () => _closeServer(server, force: true)),
      _drainJobs(scheduler, idleLimit),
    ]);
    // Handlers have released the database and fetchers; let normal replies
    // flush briefly, then release. No force close here: any reply still
    // streaming gets a short grace, and closing resources does not abort it.
    await _drainResponses(_requests);
    await _releaseResources();
  }

  static Future<void> _closeServer(HttpServer? server, {required bool force}) async {
    if (server == null) return;
    try {
      await server.close(force: force);
    } on Object catch (e) {
      _log.warning('HTTP server close (force: $force) failed: $e');
    }
  }

  /// Waits for in-flight HTTP handlers to settle. Normal in-flight uploads and
  /// admin handlers get [idleLimit] plus [forceGrace] to finish; a stalled
  /// request (for example an unauthenticated client holding or trickling a
  /// body open) then has its connection force-closed so shutdown is bounded.
  static Future<void> _drainRequests(
    _RequestTracker tracker,
    Duration idleLimit, {
    Duration forceGrace = const Duration(seconds: 2),
    Future<void> Function()? forceClose,
  }) async {
    if (await tracker.idleHandlers(limit: idleLimit)) return;
    _log.warning('HTTP requests still running after ${idleLimit.inSeconds}s; waiting up to ${forceGrace.inSeconds}s more before forcing stalled connections closed');
    if (await tracker.idleHandlers(limit: forceGrace)) return;
    _log.warning('HTTP requests still stalled after ${forceGrace.inSeconds}s; force-closing their connections');
    await forceClose?.call();
    if (await tracker.idleHandlers(limit: forceGrace)) return;
    _log.severe('HTTP handlers still running after forced connection close; releasing Hub resources');
  }

  /// Response streams only read already-built bytes/files after their handler
  /// returned, so a stalled client must not hold shutdown forever; give normal
  /// replies a short grace to flush before the resources are released.
  static Future<void> _drainResponses(_RequestTracker tracker) async {
    const grace = Duration(seconds: 2);
    if (!await tracker.idleResponses(limit: grace)) {
      _log.warning('HTTP responses still streaming after ${grace.inSeconds}s; releasing the Hub resources while they finish');
    }
  }

  /// Waits for in-flight jobs to settle. There is no unawaited deferred
  /// cleanup: closing the database underneath a writing job was the HUB-2 bug.
  static Future<void> _drainJobs(Scheduler scheduler, Duration idleLimit) async {
    if (await scheduler.idle(limit: idleLimit)) return;
    _log.warning('Jobs still running after ${idleLimit.inSeconds}s; waiting for them to settle before closing the Hub');
    await scheduler.waitIdle();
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


/// Counts HTTP requests inside the handler pipeline until their response body
/// has finished. Shutdown waits for this to reach zero before closing the
/// database and fetchers (HUB-2). WebSocket upgrades are hijacked
/// ([HijackException]) and released immediately; their sessions are closed by
/// [ConnectionHub.closeAll], so waiting here cannot deadlock on them.
class _RequestTracker {
  int _active = 0;
  int _responses = 0;
  bool _draining = false;
  Completer<void>? _handlersIdle;
  Completer<void>? _responsesIdle;
  final Map<String, int> _labels = {};

  int get active => _active;
  int get responses => _responses;

  void beginDrain() => _draining = true;

  Middleware get middleware => (inner) => (request) async {
        final label = '${request.method} /${request.url.path}';
        if (_draining) return jsonError(503, 'shutting_down', 'The Hub is shutting down');
        _active++;
        _labels[label] = (_labels[label] ?? 0) + 1;
        try {
          final res = await inner(request);
          _responses++;
          return res.change(body: _trackBody(res.read()));
        } finally {
          _active--;
          final n = (_labels[label] ?? 1) - 1;
          if (n <= 0) {
            _labels.remove(label);
          } else {
            _labels[label] = n;
          }
          if (_active == 0) {
            _handlersIdle?.complete();
            _handlersIdle = null;
          }
        }
      };

  Stream<List<int>> _trackBody(Stream<List<int>> body) async* {
    try {
      yield* body;
    } finally {
      _responses--;
      if (_responses == 0) {
        _responsesIdle?.complete();
        _responsesIdle = null;
      }
    }
  }

  Future<bool> idleHandlers({Duration limit = const Duration(seconds: 5)}) async {
    if (_active == 0) return true;
    try {
      await (_handlersIdle ??= Completer<void>()).future.timeout(limit);
    } on TimeoutException {
      if (_active > 0) {
        final pending = _labels.entries.map((e) => e.value > 1 ? '${e.key} x${e.value}' : e.key).join(', ');
        _log.warning('HTTP requests still running: $pending');
      }
    }
    return _active == 0;
  }

  Future<bool> idleResponses({required Duration limit}) async {
    if (_responses == 0) return true;
    try {
      await (_responsesIdle ??= Completer<void>()).future.timeout(limit);
    } on TimeoutException {
      // The warning is logged by the caller.
    }
    return _responses == 0;
  }
}

/// Test-only job used by the Solo shutdown tests (`DearthHub.start(...,
/// debugHeldJob: true)`): it behaves like a long job finishing an in-flight
/// write. `requestStop()` records that the scheduler asked it to stop, but the
/// run returns only once the test writes `<dataDir>/held.release`.
class _DebugHeldJob implements HubJob, StoppableJob {
  _DebugHeldJob(this.dir);
  final String dir;
  final Completer<void> _started = Completer<void>();

  Future<void> get started => _started.future;

  @override
  String get id => 'debug-held';

  @override
  Duration nextDelay() => const Duration(hours: 1);

  @override
  void requestStop() {
    try {
      File('$dir${Platform.pathSeparator}held.stop-requested').writeAsStringSync('1');
    } on Object {
      // The data folder is still there during shutdown; ignore diagnostics.
    }
  }

  @override
  Future<void> run() async {
    File('$dir${Platform.pathSeparator}held.started').writeAsStringSync('1');
    if (!_started.isCompleted) _started.complete();
    final release = File('$dir${Platform.pathSeparator}held.release');
    while (!release.existsSync()) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    // Keep going briefly after the stop request like a job finishing its
    // in-flight write phase before it can return.
    await Future<void>.delayed(const Duration(milliseconds: 150));
    File('$dir${Platform.pathSeparator}held.done').writeAsStringSync('1');
  }
}
