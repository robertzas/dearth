import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'built_in_hub.dart';

const bool supported = true;

_IoHub? _current;
BuiltInHub? get current => _current;

/// The Hub currently settling its stop; start()/erase() wait on it so the
/// data folder is never touched before its isolate has ended. A failed forced
/// stop clears the latch so a later start()/erase() can retry the kill.
_IoHub? _stoppingHub;

/// Long enough for the Hub's own bounded shutdown (8 s HTTP idle + grace and
/// jobs drain, then resource release) to finish normally; only a genuinely
/// stuck phase is force-terminated.
const Duration _defaultStopGrace = Duration(seconds: 30);

final bool _isPosix = !Platform.isWindows;

bool _chmod(String path, String mode) {
  if (!_isPosix) return true;
  try {
    return Process.runSync('chmod', [mode, path]).exitCode == 0;
  } on Object {
    return false;
  }
}

/// Creates [dir] (and missing parents) at mode 0700 from the instant it exists
/// on POSIX, and tightens an existing folder best effort.
void _preparePrivateDir(Directory dir) {
  if (!_isPosix) {
    dir.createSync(recursive: true);
    return;
  }
  final r = Process.runSync('sh', ['-c', r'umask 077 && mkdir -p -- "$1"', 'dearth-private-dir', dir.path]);
  if (r.exitCode != 0) throw FileSystemException('Could not create the Hub data folder', dir.path);
  _chmod(dir.path, '700');
}

/// Creates [file] empty at mode 0600 from the first moment it exists on POSIX.
void _createPrivateFile(File file) {
  if (_isPosix) {
    final r = Process.runSync('sh', ['-c', r'umask 077 && set -C && : > "$1"', 'dearth-private-file', file.path]);
    if (r.exitCode != 0) throw FileSystemException('Could not create a private file', file.path);
  } else {
    file.createSync();
  }
  _chmod(file.path, '600');
}

Future<String> _dataDir() async => builtInHubDirOverride ?? p.join((await getApplicationSupportDirectory()).path, 'hub');

/// Stops the running/last Hub and waits until its isolate has actually
/// exited. If the previous forced stop failed, retry the kill instead of
/// awaiting a latched error forever.
Future<void> _stopCurrent() async {
  final current = _current;
  if (current != null) {
    // stop() already waits until the isolate has exited (or the bounded forced
    // stop completed), so there is no separate global future to await here.
    await current.stop();
    return;
  }
  final pending = _stoppingHub;
  if (pending != null) await pending.stop();
}

Future<BuiltInHub> start({
  int port = 0,
  String? timezone,
  List<SetupRow> setup = const [],
  ({String name, String role})? enroll,
  // Test-only hook: run a job that stays busy until a release file appears, so
  // the Solo stop/erase path can be tested with an in-flight long job. The
  // stop grace can be shortened for tests that verify the bounded forced stop.
  @visibleForTesting bool debugHeldJob = false,
  @visibleForTesting Duration debugStopGrace = _defaultStopGrace,
  @visibleForTesting bool debugFailForcedStop = false,
}) async {
  await _stopCurrent();
  final dir = await _dataDir();
  final inbox = ReceivePort();
  final exit = ReceivePort();
  final ready = Completer<(int, String?, SendPort)>();
  final exited = Completer<void>();
  inbox.listen((Object? m) {
    switch (m) {
      case ('ready', final int port, final String? code, final SendPort control):
        ready.complete((port, code, control));
      case ('log', final int level, final String logger, final String message):
        // The Hub's warnings join the app's trail (release builds print
        // nothing else); its per-request info lines stay quiet.
        if (level >= Level.WARNING.value) debugPrint('Dearth hub [$logger] $message');
      case ('error', final String error, final String stack):
        if (!ready.isCompleted) ready.completeError(StateError(error), StackTrace.fromString(stack));
        debugPrint('Dearth hub failed: $error\n$stack');
    }
  });
  exit.listen((_) {
    if (!ready.isCompleted) ready.completeError(StateError('The built-in Hub stopped while starting'));
    if (!exited.isCompleted) exited.complete();
    inbox.close();
    exit.close();
  });
  final isolate = await Isolate.spawn(_main, (inbox.sendPort, dir, port, timezone, setup, enroll, debugHeldJob), debugName: 'dearth-hub', onExit: exit.sendPort);
  final (int, String?, SendPort) started;
  try {
    started = await ready.future;
  } on Object {
    // Clean up the failed attempt's isolate and message ports before the
    // caller sees the error.
    try {
      isolate.kill(priority: Isolate.immediate);
    } on Object {
      // Already gone.
    }
    try {
      await exited.future.timeout(const Duration(seconds: 2));
    } on Object {
      // Best effort: the isolate was already exiting.
    }
    rethrow;
  }
  final (bound, code, control) = started;
  return _current = _IoHub(control, Uri.parse('http://127.0.0.1:$bound'), code, exited.future, isolate, debugStopGrace, debugFailForcedStop);
}

/// Whether [error] is the socket error for "the preferred port was taken"
/// (EADDRINUSE on Linux/Android/macOS/Windows). Only that startup failure may
/// fall back to an ephemeral port; database/config/asset failures must be
/// reported as themselves (HUB-13).
@visibleForTesting
bool isAddressInUseError(Object error) {
  if (error is! SocketException) return false;
  final code = error.osError?.errorCode;
  if (code == 98 || code == 48 || code == 10048) return true;
  final text = '${error.message} ${error.osError?.message ?? ''}'.toLowerCase();
  return text.contains('address already in use') || text.contains('shared flag to bind()') || text.contains('errno = 98') || text.contains('errno = 48');
}

Future<void> erase() async {
  await _stopCurrent();
  final dir = Directory(await _dataDir());
  if (dir.existsSync()) await dir.delete(recursive: true);
}

class _IoHub implements BuiltInHub {
  _IoHub(this._control, this.url, this.enrollCode, this.exited, this._isolate, this._stopGrace, this._failForcedStop);
  final SendPort _control;
  @override
  final Uri url;
  @override
  final String? enrollCode;
  @override
  final Future<void> exited;
  final Isolate _isolate;
  final Duration _stopGrace;
  bool _failForcedStop;
  Future<void>? _stopping;

  @override
  Future<void> stop() {
    final existing = _stopping;
    if (existing != null) return existing;
    if (_current == this) _current = null;
    _stoppingHub = this;
    final future = _performStop();
    _stopping = future;
    // A failed forced stop must not latch: reset the attempt latch so a later
    // stop()/start()/erase() can retry the kill once the isolate's exit is
    // observed.
    unawaited(future.then<void>(
      (_) {
        if (identical(_stoppingHub, this)) _stoppingHub = null;
      },
      onError: (Object _, StackTrace _) {
        if (identical(_stopping, future)) _stopping = null;
      },
    ));
    return future;
  }

  Future<void> _performStop() async {
    _control.send('stop');
    // The Hub asks its jobs to stop, drains in-flight jobs and HTTP handlers,
    // closes its sockets and database and releases its lock before
    // Isolate.exit(). Give those cooperative checks a bounded grace to finish;
    // if a genuinely stuck phase ignores them, terminate the isolate explicitly
    // rather than letting stop()/erase() wait forever. The isolate exit is
    // always confirmed before this completes, so erase() never deletes the
    // data folder under a live isolate.
    final warning = Timer.periodic(const Duration(seconds: 2), (t) {
      debugPrint('Dearth hub is still shutting down after ${t.tick * 2}s; waiting for jobs and requests to settle');
    });
    try {
      await exited.timeout(_stopGrace);
      } on TimeoutException {
      final grace = _stopGrace.inMilliseconds >= 1000 ? '${_stopGrace.inSeconds}s' : '${_stopGrace.inMilliseconds}ms';
      debugPrint('Dearth hub did not stop within $grace; forcing the isolate to exit');
      _isolate.kill(priority: Isolate.immediate);
      if (_failForcedStop) {
        _failForcedStop = false;
        throw StateError('The built-in Hub did not exit after a forced stop');
      }
      try {
        await exited.timeout(const Duration(seconds: 3));
      } on TimeoutException {
        throw StateError('The built-in Hub did not exit after a forced stop');
      }
    } finally {
      warning.cancel();
    }
  }
}

/// The Hub isolate: start, report the port, serve until asked to stop.
Future<void> _main((SendPort, String, int, String?, List<SetupRow>, ({String name, String role})?, bool) args) async {
  final (reply, dir, preferredPort, timezone, setup, enroll, debugHeldJob) = args;
  Logger.root.level = Level.INFO;
  final logs = Logger.root.onRecord.listen((r) => reply.send(('log', r.level.value, r.loggerName, r.message)));
  final control = ReceivePort();
  DearthHub? hub;
  try {
    ensureTimeZones();
    _preparePrivateDir(Directory(dir));
    final secretFile = File(p.join(dir, 'secret.key'));
    if (!secretFile.existsSync()) {
      _createPrivateFile(secretFile);
      secretFile.writeAsStringSync(randomToken());
      _chmod(secretFile.path, '600');
    } else {
      _chmod(secretFile.path, '600');
    }
    final fresh = !File(p.join(dir, 'dearth.db')).existsSync();
    HubConfig config(int boundPort) =>
        HubConfig(dataDir: dir, secretKey: secretFile.readAsStringSync().trim(), secretKeyGenerated: true, host: '127.0.0.1', port: boundPort, contact: 'dearth-app', useVips: false);
    // Bind the preferred port directly and retry on 0 only when that port was
    // stolen in the meantime (HUB-13): no probe-then-bind TOCTOU window. Any
    // other startup failure (migrations, config, assets) is reported as-is.
    try {
      hub = await DearthHub.start(config(preferredPort <= 0 ? 0 : preferredPort), timezone: timezone, debugHeldJob: debugHeldJob);
    } on SocketException catch (e) {
      if (preferredPort <= 0 || !isAddressInUseError(e)) rethrow;
      hub = await DearthHub.start(config(0), timezone: timezone, debugHeldJob: debugHeldJob);
    }
    if (setup.isNotEmpty) {
      final k = hub.context.kernel;
      final ops = [for (final (table, id, fields) in setup) k.mutator.makeOp(table, id, fields)];
      await k.write(ops);
    }
    // Fresh Solo setup rows (Hub boot defaults + onboarding placeholder) are
    // tagged Hub-locally so a later backup restore can replace/remove them
    // without overriding real local edits (OPS-9).
    if (fresh) await _recordSoloSeeds(hub.context.kernel);
    final code = enroll == null ? null : await hub.context.auth.enroll(name: enroll.name, role: enroll.role, admin: true);
    reply.send(('ready', hub.port, code, control.sendPort));
    await control.firstWhere((m) => m == 'stop');
    final running = hub;
    hub = null;
    // stop() waits for running jobs to settle and for the database and lock
    // to be released; only then may this isolate exit (HUB-2).
    await running.stop();
  } on Object catch (e, st) {
    final running = hub;
    if (running != null) {
      try {
        await running.stop();
      } on Object {
        // Best effort; the isolate is exiting anyway.
      }
    }
    reply.send(('error', '$e', '$st'));
  }
  control.close();
  await logs.cancel();
  // Whatever the Hub left open (a timer, a socket) ends with the isolate.
  Isolate.exit();
}

/// Remembers the rows a freshly set-up Solo Hub starts with, with their field
/// clocks, in the Hub-local kv (never synced).
Future<void> _recordSoloSeeds(HubKernel kernel) async {
  final rows = <Map<String, String>>[];
  for (final table in kernel.store.syncedTables) {
    if (table == 'devices') continue;
    for (final row in await kernel.store.readAll(table)) {
      final id = row['id'];
      final clock = row['sync_clock'];
      if (id is! String || clock is! String || clock.isEmpty || clock == '{}') continue;
      rows.add({'table': table, 'id': id, 'clock': clock});
    }
  }
  if (rows.isNotEmpty) await kernel.db.kvSet('solo.seedRows', jsonEncode(rows));
}
