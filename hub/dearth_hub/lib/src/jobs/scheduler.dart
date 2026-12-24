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

/// Runs jobs on their cadence, never overlapping the same job, recording
/// health in `job_states`. `runNow` coalesces bursts of triggers. A run that
/// passes its job's limit is given up on, so the job runs again: a run that
/// never ended used to stop its job until the Hub restarted.
class Scheduler {
  Scheduler(this.store);

  final JobStore store;
  final Map<String, HubJob> _jobs = {};
  final Map<String, Duration> _limits = {};
  final Map<String, Timer> _timers = {};
  final Set<String> _running = {};
  final Set<String> _rerun = {};
  final _random = math.Random();
  bool _stopped = false;
  Completer<void>? _idle;

  /// The second net under the fetcher's own timeouts. A run can't be stopped,
  /// only no longer waited for, so [limit] is well past the longest honest
  /// run: a shorter one would have two of them at work at once.
  void register(HubJob job, {Duration limit = const Duration(minutes: 30)}) {
    _jobs[job.id] = job;
    _limits[job.id] = limit;
  }

  Iterable<HubJob> get jobs => _jobs.values;

  void start() {
    var stagger = 2;
    for (final job in _jobs.values) {
      _schedule(job.id, Duration(seconds: stagger));
      stagger += 3;
    }
  }

  /// Runs [id] soon (debounced by [delay]); if running, runs again after.
  void runNow(String id, {Duration delay = const Duration(milliseconds: 300)}) {
    if (!_jobs.containsKey(id) || _stopped) return;
    if (_running.contains(id)) {
      _rerun.add(id);
      return;
    }
    _schedule(id, delay);
  }

  Future<void> runAndWait(String id) async {
    final job = _jobs[id];
    if (job == null) return;
    _timers.remove(id)?.cancel();
    await _execute(job);
  }

  void _schedule(String id, Duration delay) {
    _timers.remove(id)?.cancel();
    if (_stopped) return;
    _timers[id] = Timer(delay, () => unawaited(_execute(_jobs[id]!)));
  }

  Future<void> _execute(HubJob job) async {
    if (_running.contains(job.id)) {
      _rerun.add(job.id);
      return;
    }
    _running.add(job.id);
    final started = DateTime.now().millisecondsSinceEpoch;
    try {
      final limit = _limits[job.id]!;
      await job.run().timeout(limit, onTimeout: () => throw TimeoutException('The run never ended', limit));
      await store.write(job.id, lastRunMs: started, lastOkMs: DateTime.now().millisecondsSinceEpoch, clearError: true);
    } on Object catch (e, st) {
      // Cut short by the Hub stopping, not a failure; and the database may be closed.
      if (_stopped) return;
      _log.warning('Job ${job.id} failed: $e', e, st);
      await store.write(job.id, lastRunMs: started, lastError: '$e');
    } finally {
      _running.remove(job.id);
      if (_rerun.remove(job.id)) {
        _schedule(job.id, const Duration(milliseconds: 200));
      } else {
        final base = job.nextDelay();
        final jitter = Duration(milliseconds: _random.nextInt(math.max(1, base.inMilliseconds ~/ 20)));
        _schedule(job.id, base + jitter);
      }
      if (_running.isEmpty) {
        _idle?.complete();
        _idle = null;
      }
    }
  }

  /// Waits for the runs under way to end, [limit] at most: the database must
  /// not close under one that is writing.
  Future<void> idle({Duration limit = const Duration(seconds: 5)}) async {
    if (_running.isEmpty) return;
    await (_idle ??= Completer()).future.timeout(limit, onTimeout: () => _log.warning('Still running: ${_running.join(', ')}'));
  }

  /// Starts nothing more; [idle] waits for what is running.
  void stop() {
    _stopped = true;
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
  }
}
