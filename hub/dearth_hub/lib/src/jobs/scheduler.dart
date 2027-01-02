import 'dart:async';
import 'dart:math' as math;

import 'package:logging/logging.dart';

import '../storage.dart';

final _log = Logger('jobs');

/// A periodic Hub job (SPEC §14.3).
abstract class HubJob {
  String get id;

  /// Delay until the next run (jobs may adapt their cadence).
  Duration nextDelay();

  Future<void> run();
}

/// A job that can stop cooperatively when the Hub shuts down. Jobs that do
/// not implement it are waited for (bounded) and their resources are left
/// alone while they finish (HUB-2).
abstract interface class StoppableJob implements HubJob {
  /// Called once on shutdown; [run] should return soon between steps.
  void requestStop();
}

/// Runs jobs on their cadence, never overlapping the same job, recording
/// health in `job_states`. `runNow` coalesces bursts of triggers.
///
/// A run that passes its job's limit is marked failed, but its slot is held
/// until the original future actually settles: starting another run while the
/// old one is still mutating blobs/kernel was the HUB-2 overlap bug. A stuck
/// job stays unhealthy (and unstuck by the next Hub start) rather than
/// compounding the damage.
class Scheduler {
  Scheduler(this.store);

  final JobStore store;
  final Map<String, HubJob> _jobs = {};
  final Map<String, Duration> _limits = {};
  final Map<String, Timer> _timers = {};
  final Map<String, Future<void>> _inflight = {};
  final Set<String> _rerun = {};
  final _random = math.Random();
  bool _stopped = false;
  Completer<void>? _idle;

  /// Used when a job's [HubJob.nextDelay] throws, so one bad cadence cannot
  /// leave the job without a timer (M7).
  static const _fallbackDelay = Duration(minutes: 5);

  /// The second net under the fetcher's own timeouts. A timed-out run keeps
  /// its slot until it returns; [limit] is well past the longest honest run.
  void register(HubJob job, {Duration limit = const Duration(minutes: 30)}) {
    _jobs[job.id] = job;
    _limits[job.id] = limit;
  }

  Iterable<HubJob> get jobs => _jobs.values;

  void start() {
    if (_stopped) return;
    var stagger = 2;
    for (final job in _jobs.values) {
      _schedule(job.id, Duration(seconds: stagger));
      stagger += 3;
    }
  }

  /// Runs [id] soon (debounced by [delay]); if running, runs again after.
  void runNow(String id, {Duration delay = const Duration(milliseconds: 300)}) {
    if (!_jobs.containsKey(id) || _stopped) return;
    if (_inflight.containsKey(id)) {
      _rerun.add(id);
      return;
    }
    _schedule(id, delay);
  }

  /// Runs [id] now (or joins the run already under way) and waits for its end.
  Future<void> runAndWait(String id) async {
    if (_stopped) return;
    final job = _jobs[id];
    if (job == null) return;
    _timers.remove(id)?.cancel();
    final existing = _inflight[id];
    if (existing != null) return existing;
    await _execute(job);
  }

  void _schedule(String id, Duration delay) {
    _timers.remove(id)?.cancel();
    if (_stopped) return;
    _timers[id] = Timer(delay, () {
      // _run must not throw, but guard the timer boundary too: an unhandled
      // async error from a timer takes down the whole Hub zone (M7).
      unawaited(_execute(_jobs[id]!).catchError((Object e, StackTrace st) {
        _log.severe('Job $id failed outside its run: $e', e, st);
      }));
    });
  }

  Future<void> _execute(HubJob job) async {
    if (_stopped) return;
    if (_inflight.containsKey(job.id)) {
      _rerun.add(job.id);
      return;
    }
    final future = _run(job);
    _inflight[job.id] = future;
    try {
      await future;
    } finally {
      // _run's finally already removed the entry and scheduled the next run;
      // remove defensively if a future implementation changes.
      _inflight.remove(job.id)?.ignore();
    }
  }

  Future<void> _run(HubJob job) async {
    final started = DateTime.now().millisecondsSinceEpoch;
    final limit = _limits[job.id]!;
    Future<void>? run;
    void scheduleNext() {
      try {
        if (_rerun.remove(job.id)) {
          _schedule(job.id, const Duration(milliseconds: 200));
        } else if (!_stopped) {
          final base = job.nextDelay();
          final jitter = Duration(milliseconds: _random.nextInt(math.max(1, base.inMilliseconds ~/ 20)));
          _schedule(job.id, base + jitter);
        }
      } on Object catch (e, st) {
        _log.severe('Job ${job.id} failed to pick its next delay; using ${_fallbackDelay.inMinutes} min', e, st);
        if (!_stopped) {
          try {
            _schedule(job.id, _fallbackDelay);
          } on Object catch (e2, st2) {
            _log.severe('Job ${job.id} could not schedule its fallback run: $e2', e2, st2);
          }
        }
      } finally {
        if (_inflight.isEmpty) {
          _idle?.complete();
          _idle = null;
        }
      }
    }

    try {
      // Future.sync turns a synchronous throw in job.run() into a failed
      // future too, so the error is recorded and the next run still schedules.
      final future = Future.sync(job.run);
      run = future;
      await future.timeout(
        limit,
        onTimeout: () {
          throw TimeoutException('The run never ended', limit);
        },
      );
      if (!_stopped) {
        await _recordState(job.id, lastRunMs: started, lastOkMs: DateTime.now().millisecondsSinceEpoch, clearError: true);
      }
    } on TimeoutException catch (e, st) {
      if (!_stopped) {
        _log.warning('Job ${job.id} timed out after ${limit.inSeconds}s; holding its slot until the run ends', e, st);
        await _recordState(job.id, lastRunMs: started, lastError: '$e');
      }
      // Hold the slot until the original future settles (never overlap it),
      // even during shutdown: closing the database under a still-running job
      // was the HUB-2 bug. Catch late errors so it cannot become unhandled.
      final pending = run;
      if (pending != null) await pending.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    } on Object catch (e, st) {
      if (!_stopped) {
        _log.warning('Job ${job.id} failed: $e', e, st);
        await _recordState(job.id, lastRunMs: started, lastError: '$e');
      }
    } finally {
      _inflight.remove(job.id)?.ignore();
      scheduleNext();
    }
  }

  /// Saves job health, logging a DB/disk failure instead of letting it escape
  /// the run and become an unhandled timer error (M7).
  Future<void> _recordState(String id, {int? lastRunMs, int? lastOkMs, String? lastError, bool clearError = false}) async {
    try {
      await store.write(id, lastRunMs: lastRunMs, lastOkMs: lastOkMs, lastError: lastError, clearError: clearError);
    } on Object catch (e, st) {
      _log.severe('Job $id state could not be saved: $e', e, st);
    }
  }

  /// Waits for the runs under way to end, up to [limit]. Returns true when
  /// no run is left, false when the limit passed and some are still going:
  /// callers must not close the database under them in that case.
  Future<bool> idle({Duration limit = const Duration(seconds: 5)}) async {
    if (_inflight.isEmpty) return true;
    try {
      await (_idle ??= Completer()).future.timeout(limit);
    } on TimeoutException {
      if (_inflight.isNotEmpty) _log.warning('Still running: ${_inflight.keys.join(', ')}');
    }
    return _inflight.isEmpty;
  }

  /// Waits until every run under way has ended, without a deadline. Shutdown
  /// uses this after [idle] warns, so the database and lock are never closed
  /// under a job that is still writing (HUB-2).
  Future<void> waitIdle() async {
    while (_inflight.isNotEmpty) {
      await (_idle ??= Completer()).future;
    }
  }

  /// Starts nothing more; [idle] waits for what is running. Jobs that can
  /// stop cooperatively are asked to do so first.
  void stop() {
    if (_stopped) return;
    _stopped = true;
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
    for (final job in _jobs.values) {
      if (job is StoppableJob) job.requestStop();
    }
  }
}
