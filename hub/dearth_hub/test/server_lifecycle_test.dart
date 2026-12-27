import 'dart:async';
import 'dart:io';

import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_hub/src/jobs/scheduler.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _HeldJob implements HubJob {
  final _started = Completer<void>();
  final _release = Completer<void>();

  Future<void> get started => _started.future;
  void release() => _release.complete();

  @override
  String get id => 'held';

  @override
  Duration nextDelay() => const Duration(hours: 1);

  @override
  Future<void> run() async {
    if (!_started.isCompleted) _started.complete();
    await _release.future;
  }
}

class _StoppableHeldJob implements HubJob, StoppableJob {
  final _started = Completer<void>();
  final _stopRequested = Completer<void>();
  bool stopped = false;

  Future<void> get started => _started.future;

  @override
  String get id => 'stoppable-held';

  @override
  Duration nextDelay() => const Duration(hours: 1);

  @override
  void requestStop() {
    stopped = true;
    if (!_stopRequested.isCompleted) _stopRequested.complete();
  }

  @override
  Future<void> run() async {
    if (!_started.isCompleted) _started.complete();
    await _stopRequested.future;
  }
}

HubConfig _config(String dir) => HubConfig(
      dataDir: dir,
      secretKey: 'a' * 64,
      port: 0,
      host: '127.0.0.1',
      fakeProviders: true,
      adminPassword: 'test-admin',
      jobsEnabled: false,
      useVips: false,
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('dearth-server-lifecycle-test'));
  tearDown(() => dir.delete(recursive: true));

  test('HUB-2: stop waits for a held job to settle before closing the database or releasing the lock', () async {
    final data = p.join(dir.path, 'data');
    final cfg = _config(data);
    final hub = await DearthHub.start(cfg, listen: false);
    final held = _HeldJob();
    hub.context.scheduler.register(held);
    hub.context.scheduler.runNow('held', delay: Duration.zero);
    await held.started;

    var stopped = false;
    final stopping = hub.stop(idleLimit: const Duration(milliseconds: 50)).then((_) => stopped = true);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(stopped, isFalse, reason: 'stop does not return with cleanup still pending');
    // Still open for the job that is writing: a query works and the lock holds.
    expect(await hub.db.select(hub.db.households).get(), isNotEmpty);
    await expectLater(DearthHub.start(cfg, listen: false), throwsA(isA<StateError>()));

    held.release();
    await stopping;
    expect(stopped, isTrue);
    // Cleanup completed before stop returned: the database is closed and the
    // data directory is free for the next Hub start.
    await expectLater(hub.db.select(hub.db.households).get(), throwsA(isA<StateError>()));
    final second = await DearthHub.start(cfg, listen: false);
    await second.stop();
  });

  test('HUB-2: stop asks a StoppableJob to cancel, waits for it, and releases resources', () async {
    final data = p.join(dir.path, 'data');
    final cfg = _config(data);
    final hub = await DearthHub.start(cfg, listen: false);
    final job = _StoppableHeldJob();
    hub.context.scheduler.register(job);
    hub.context.scheduler.runNow(job.id, delay: Duration.zero);
    await job.started;

    await hub.stop().timeout(const Duration(seconds: 5));
    expect(job.stopped, isTrue, reason: 'the scheduler asks every StoppableJob to stop');
    await expectLater(hub.db.select(hub.db.households).get(), throwsA(isA<StateError>()));
    final second = await DearthHub.start(cfg, listen: false);
    await second.stop();
  });

  test('stop is idempotent and closes both fetchers/resources cleanly', () async {
    final cfg = _config(p.join(dir.path, 'data'));
    final hub = await DearthHub.start(cfg, listen: false);
    await Future.wait([hub.stop(), hub.stop()]);
    await hub.stop();
    await expectLater(hub.db.select(hub.db.households).get(), throwsA(isA<StateError>()));
  });
}
