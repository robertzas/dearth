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

Future<void> _until(FutureOr<bool> Function() done) async {
  final watch = Stopwatch()..start();
  while (!await done()) {
    if (watch.elapsed > const Duration(seconds: 10)) fail('it never happened');
    await Future<void>.delayed(const Duration(milliseconds: 10));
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

  test('HUB-2: stop does not close the database or lock under a job still running past the idle limit', () async {
    final data = p.join(dir.path, 'data');
    final cfg = _config(data);
    final hub = await DearthHub.start(cfg, listen: false);
    final held = _HeldJob();
    hub.context.scheduler.register(held);
    hub.context.scheduler.runNow('held', delay: Duration.zero);
    await held.started;

    await hub.stop(idleLimit: const Duration(milliseconds: 50));
    // Still open for the job that is writing: a query works and the lock holds.
    expect(await hub.db.select(hub.db.households).get(), isNotEmpty);
    await expectLater(DearthHub.start(cfg, listen: false), throwsA(isA<StateError>()));

    held.release();
    // Once the job settles, deferred cleanup closes the database and frees
    // the directory for the next Hub start.
    DearthHub? second;
    await _until(() async {
      try {
        second = await DearthHub.start(cfg, listen: false);
        return true;
      } on StateError {
        return false;
      }
    });
    await second!.stop();
  });

  test('stop is idempotent and closes both fetchers/resources cleanly', () async {
    final cfg = _config(p.join(dir.path, 'data'));
    final hub = await DearthHub.start(cfg, listen: false);
    await Future.wait([hub.stop(), hub.stop()]);
    await hub.stop();
    await expectLater(hub.db.select(hub.db.households).get(), throwsA(isA<StateError>()));
  });
}
