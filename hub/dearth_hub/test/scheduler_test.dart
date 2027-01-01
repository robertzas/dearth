import 'dart:async';

import 'package:dearth_hub/src/jobs/scheduler.dart';
import 'package:dearth_hub/src/storage.dart';
import 'package:logging/logging.dart';
import 'package:test/test.dart';

/// A job whose runs end only when the test says so.
class _HeldJob implements HubJob {
  final runs = <Completer<void>>[];

  @override
  String get id => 'held';

  /// Soon after the first run, then not again in a test's lifetime.
  @override
  Duration nextDelay() => runs.length < 2 ? const Duration(milliseconds: 10) : const Duration(hours: 1);

  @override
  Future<void> run() => (runs..add(Completer())).last.future;
}

Future<void> _until(FutureOr<bool> Function() done) async {
  final watch = Stopwatch()..start();
  while (!await done()) {
    if (watch.elapsed > const Duration(seconds: 10)) fail('it never happened');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// How the Hub runs its jobs (SPEC §14.3).
void main() {
  late JobStore store;
  late Scheduler scheduler;
  late _HeldJob job;

  setUp(() {
    final db = openHubDatabase(path: '', inMemory: true);
    store = JobStore(db);
    scheduler = Scheduler(store);
    job = _HeldJob();
    addTearDown(() async {
      scheduler.stop();
      await db.close();
    });
  });

  test('a stuck job is marked failed at its limit, never overlapped, and runs again once the old run settles', () async {
    scheduler
      ..register(job, limit: const Duration(milliseconds: 100))
      ..runNow('held', delay: Duration.zero);
    await _until(() async => (await store.read('held'))?.lastError != null);
    expect((await store.read('held'))!.lastError, contains('The run never ended'));
    expect(job.runs, hasLength(1), reason: 'the timed-out run still owns the slot (HUB-2)');

    job.runs.single.complete();
    await _until(() => job.runs.length == 2);
    job.runs.last.complete();
    await _until(() async => (await store.read('held'))!.lastOkMs != null);
    expect((await store.read('held'))!.lastError, isNull, reason: 'a good run clears it');
  });

  test('runAndWait joins the run already in progress instead of starting a second one', () async {
    scheduler
      ..register(job)
      ..runNow('held', delay: Duration.zero);
    await _until(() => job.runs.length == 1);
    var waited = false;
    final waiting = scheduler.runAndWait('held').then((_) => waited = true);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(waited, isFalse);
    expect(job.runs, hasLength(1));
    job.runs.single.complete();
    await waiting;
    expect(waited, isTrue);
  });

  test('a Hub that stops waits for the run under way, and one cut short is not a failure', () async {
    scheduler
      ..register(job)
      ..runNow('held', delay: Duration.zero);
    await _until(() => job.runs.length == 1);
    scheduler.stop();
    var idle = false;
    final waiting = scheduler.idle().then((_) => idle = true);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(idle, isFalse);

    job.runs.single.completeError(StateError('connection closed'));
    await waiting;
    expect(await store.read('held'), isNull);
    expect(job.runs, hasLength(1), reason: 'nor does it start again');
  });

  test('a Hub that stops does not wait for ever', () async {
    scheduler
      ..register(job)
      ..runNow('held', delay: Duration.zero);
    await _until(() => job.runs.length == 1);
    scheduler.stop();
    await scheduler.idle(limit: const Duration(milliseconds: 20));
    job.runs.single.complete();
  });

  test('a run that settles after timing out starts the next one only then', () async {
    scheduler
      ..register(job, limit: const Duration(milliseconds: 150))
      ..runNow('held', delay: Duration.zero);
    await _until(() async => (await store.read('held'))?.lastError != null);
    expect(job.runs, hasLength(1));
    job.runs.first.complete();
    await _until(() => job.runs.length == 2);
    expect((await store.read('held'))!.lastOkMs, isNull);
    job.runs.last.complete();
    await _until(() async => (await store.read('held'))!.lastOkMs != null);
  });

  test('a trigger during a run waits for its end', () async {
    scheduler
      ..register(job)
      ..runNow('held', delay: Duration.zero);
    await _until(() => job.runs.length == 1);
    scheduler.runNow('held', delay: Duration.zero);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(job.runs, hasLength(1), reason: 'never two at once');
    job.runs.first.complete();
    await _until(() => job.runs.length == 2);
  });

  test('a synchronously throwing job records its error, keeps scheduling and does not lose its slot', () async {
    final thrower = _SyncThrowJob();
    scheduler.register(thrower, limit: const Duration(seconds: 5));
    await scheduler.runAndWait('sync-throw');
    final state = await store.read('sync-throw');
    expect(state?.lastError, contains('sync boom'));
    expect(state?.lastRunMs, isNotNull);
    expect(thrower.runs, 1);
    expect(await scheduler.idle(limit: const Duration(milliseconds: 50)), isTrue);
  });

  test('runNow and runAndWait do nothing after stop()', () async {
    scheduler
      ..register(job)
      ..stop();
    scheduler.runNow('held', delay: Duration.zero);
    await scheduler.runAndWait('held');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(job.runs, isEmpty);

    await scheduler.runAndWait('missing');
    expect(await scheduler.idle(limit: const Duration(milliseconds: 10)), isTrue);
  });

  test('idle reports false when its limit passes with a job still running, and true once it settles', () async {
    scheduler
      ..register(job)
      ..runNow('held', delay: Duration.zero);
    await _until(() => job.runs.length == 1);
    expect(await scheduler.idle(limit: const Duration(milliseconds: 20)), isFalse);
    job.runs.single.complete();
    expect(await scheduler.idle(limit: const Duration(seconds: 1)), isTrue);
  });

  test('M7: a nextDelay that throws is logged, never escapes the timer, and the scheduler still stops cleanly', () async {
    final bad = _ThrowingDelayJob();
    final records = <LogRecord>[];
    final sub = Logger.root.onRecord.listen(records.add);
    addTearDown(sub.cancel);
    final errors = <Object>[];
    runZonedGuarded(() {
      scheduler
        ..register(bad)
        ..runNow(bad.id, delay: Duration.zero);
    }, (Object e, StackTrace st) => errors.add(e));
    await _until(() => bad.runs == 1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(errors, isEmpty, reason: 'the timer boundary logs and swallows scheduler failures');
    expect(records.where((r) => r.level.value >= Level.SEVERE.value && r.message.contains(bad.id)), isNotEmpty);

    final ok = _InstantJob('after-bad-delay');
    scheduler.register(ok);
    await scheduler.runAndWait(ok.id).timeout(const Duration(seconds: 5));
    scheduler.stop();
    expect(await scheduler.idle(limit: const Duration(seconds: 1)), isTrue);
  });

  test('M7: a DB error while recording a failed run is logged and does not escape _run', () async {
    final failing = _FailingWriteStore(store.db);
    final local = Scheduler(failing);
    addTearDown(local.stop);
    final thrower = _SyncThrowJob();
    local.register(thrower, limit: const Duration(seconds: 5));
    final records = <LogRecord>[];
    final sub = Logger.root.onRecord.listen(records.add);
    addTearDown(sub.cancel);

    await expectLater(local.runAndWait(thrower.id), completes);
    expect(failing.errorWrites, 1, reason: 'the failed run tried to record its error');
    expect(records.where((r) => r.level.value >= Level.SEVERE.value && r.message.contains('${thrower.id} state could not be saved')), isNotEmpty);
    expect(await local.idle(limit: const Duration(milliseconds: 50)), isTrue);
  });

  test('M7: a DB error while recording a successful run is logged and does not escape _run', () async {
    final failing = _FailingWriteStore(store.db, failAll: true);
    final local = Scheduler(failing);
    addTearDown(local.stop);
    final ok = _InstantJob('ok-write-fails');
    local.register(ok);
    final records = <LogRecord>[];
    final sub = Logger.root.onRecord.listen(records.add);
    addTearDown(sub.cancel);

    await expectLater(local.runAndWait(ok.id), completes);
    expect(failing.successWrites, 1, reason: 'the successful run tried to save its state');
    expect(records.where((r) => r.level.value >= Level.SEVERE.value && r.message.contains('${ok.id} state could not be saved')), isNotEmpty);
    expect(await local.idle(limit: const Duration(milliseconds: 50)), isTrue);
  });
}

class _SyncThrowJob implements HubJob {
  int runs = 0;

  @override
  String get id => 'sync-throw';

  @override
  Duration nextDelay() => const Duration(hours: 1);

  @override
  Future<void> run() {
    runs++;
    throw StateError('sync boom unless this slot is swallowed by the scheduler');
  }
}

class _ThrowingDelayJob implements HubJob {
  int runs = 0;

  @override
  String get id => 'bad-delay';

  @override
  Duration nextDelay() => throw StateError('no next delay');

  @override
  Future<void> run() async {
    runs++;
  }
}

class _InstantJob implements HubJob {
  _InstantJob(this.id);

  @override
  final String id;

  @override
  Duration nextDelay() => const Duration(hours: 1);

  @override
  Future<void> run() async {}
}

class _FailingWriteStore extends JobStore {
  _FailingWriteStore(super.db, {this.failAll = false});
  final bool failAll;
  int errorWrites = 0;
  int successWrites = 0;

  @override
  Future<void> write(String id, {Map<String, Object?>? data, int? lastRunMs, int? lastOkMs, String? lastError, bool clearError = false}) async {
    if (lastError != null) {
      errorWrites++;
      throw StateError('disk full');
    }
    successWrites++;
    if (failAll) throw StateError('disk full');
    return super.write(id, data: data, lastRunMs: lastRunMs, lastOkMs: lastOkMs, lastError: lastError, clearError: clearError);
  }
}
