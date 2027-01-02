import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../off_thread.dart';
import 'hub_api.dart';

List<Map<String, Object?>> _decodeOpJsonChunk(List<String> jsons) => [for (final s in jsons) jsonDecode(s) as Map<String, Object?>];

/// Thrown inside a DB transaction to roll back work whose connection stopped
/// or was replaced while the transaction was in flight.
class _StaleSync implements Exception {
  const _StaleSync();
}

/// Connection phases shown by the sync indicator (SPEC FR-HOME-04).
enum SyncPhase {
  /// Not started (demo mode) or stopped.
  idle,
  connecting,

  /// Downloading a snapshot (first start, or after a long offline gap).
  bootstrapping,

  /// Receiving missed ops.
  catchingUp,

  /// Up to date and receiving changes as they happen.
  live,

  /// Disconnected; retrying with backoff. The app keeps working offline.
  offline,

  /// The Hub no longer knows this device (revoked): re-pair needed.
  unauthorized,

  /// The Hub speaks a newer schema: update the app (SPEC §8.4.5).
  upgradeRequired,
}

@immutable
class SyncState {
  const SyncState(this.phase, {this.lastLiveMs, this.error, this.retryInS});
  final SyncPhase phase;
  final int? lastLiveMs;
  final String? error;
  final int? retryInS;

  bool get isHealthy => phase == SyncPhase.live || phase == SyncPhase.idle;
  bool get isBlocked => phase == SyncPhase.unauthorized || phase == SyncPhase.upgradeRequired;

  static const _keep = Object();

  /// A phase transition drops stale [error] and [retryInS] unless the caller
  /// passes them explicitly, so an old offline countdown never survives into
  /// connecting/live (SPEC FR-HOME-04).
  SyncState copyWith({SyncPhase? phase, Object? error = _keep, Object? retryInS = _keep}) {
    final nextPhase = phase ?? this.phase;
    final changed = phase != null && phase != this.phase;
    return SyncState(
      nextPhase,
      lastLiveMs: nextPhase == SyncPhase.live ? DateTime.now().millisecondsSinceEpoch : lastLiveMs,
      error: identical(error, _keep) ? (changed ? null : this.error) : error as String?,
      retryInS: identical(retryInS, _keep) ? (changed ? null : this.retryInS) : (retryInS as num?)?.toInt(),
    );
  }
}

/// Handles a remote command (wake, sleep, chime, screenshot…) and returns
/// result data, or throws to report failure.
typedef CommandHandler = Future<Map<String, Object?>> Function(String command, Map<String, Object?> args);

/// The device side of the sync protocol (SPEC §8.4, Appendix E).
///
/// * Local writes land in the outbox (via the [Mutator] sink) and are pushed
///   in batches of ≤ 500; acks remove them. Rejected ops trigger a repair:
///   the device re-downloads the snapshot and replays what is still pending,
///   which restores the authoritative value of the rejected rows.
/// * Remote ops apply in one transaction per message together with the
///   cursor, so a crash can never skip or double-count a batch.
/// * A snapshot is used for first sync and when the Hub has compacted past
///   our cursor; live ops arriving meanwhile wait in the queue. Until it is
///   in, no op moves the cursor: a download that fails closes the socket, and
///   the next connection asks for it again.
class SyncClient {
  SyncClient({
    required this.db,
    required this.store,
    required this.clock,
    required this.api,
    required this.token,
    required this.appVersion,
    required this.platform,
    this.initialRole,
    this.initialAdmin,
    this.initialDeviceId,
    this.onRejected,
    this.onCommand,
    this.onWelcome,
    this.telemetry,
    this.onEphemeral,
  })  : _sessionRole = initialRole,
        _sessionAdmin = initialAdmin,
        _sessionDeviceId = initialDeviceId;

  final DearthDb db;
  final SyncStore store;
  final HlcClock clock;
  final HubApi api;
  final String token;
  final String appVersion;
  final String platform;

  /// The persisted session identity at startup, used as the hello replica
  /// identity when no replica record has been saved yet (SEC-15) and to
  /// recognize this device's own pending `devices` row before the first
  /// Welcome arrives (OPS-9 restore barrier).
  final String? initialRole;
  final bool? initialAdmin;
  final String? initialDeviceId;
  String? _sessionRole;
  bool? _sessionAdmin;
  String? _sessionDeviceId;

  /// Keeps the identity fallback in step with session changes (e.g. a role
  /// update applied from Welcome) without recreating the client/socket.
  void updateIdentity({String? deviceId, String? role, bool? admin}) {
    _sessionDeviceId = deviceId;
    _sessionRole = role;
    _sessionAdmin = admin;
  }

  final void Function(List<Rejection> rejected)? onRejected;
  final CommandHandler? onCommand;

  /// Called on every accepted Welcome so the app can persist a role/admin
  /// change made on the Hub (SPEC §9.2).
  final void Function(WelcomeMsg welcome)? onWelcome;
  final Map<String, Object?> Function()? telemetry;
  final void Function(EphemeralMsg msg)? onEphemeral;

  static const cursorKey = 'sync.seq';

  /// The role/admin the local replica's snapshot was built under (SEC-15).
  /// Kept apart from the session role so a failed bootstrap after a Welcome
  /// role change still asks for a snapshot on the next connection.
  static const replicaRoleKey = 'sync.replica_role';
  static const replicaAdminKey = 'sync.replica_admin';

  /// Set when an op for a table or column this build does not know is skipped;
  /// a later build that can apply it forces one snapshot to recover history.
  static const forwardCompatKey = 'sync.forward_compat';
  static const maxBatch = 500;

  final _states = StreamController<SyncState>.broadcast();
  final _ephemeral = StreamController<EphemeralMsg>.broadcast();

  /// Non-persisted messages from the Hub (doorbell rings, SPEC §8.6).
  Stream<EphemeralMsg> get ephemeral => _ephemeral.stream;
  SyncState _state = const SyncState(SyncPhase.idle);
  SyncState get state => _state;
  Stream<SyncState> get states => _states.stream;

  WebSocketChannel? _ws;
  // ignore: cancel_subscriptions -- canceled in _doTeardown before the socket is replaced
  StreamSubscription<Object?>? _sub;
  Future<void> _queue = Future.value();
  Timer? _reconnectTimer;
  Timer? _pingTimer;
  Timer? _pongDeadline;
  Timer? _telemetryTimer;
  Timer? _ackDeadline;
  Future<void>? _teardownFuture;
  int _attempt = 0;
  bool _running = false;
  bool _welcomed = false;
  bool _disposed = false;
  bool _connecting = false;
  bool _forwardCompatRecovery = false;

  /// Test-only hook awaited at the start of teardown after the active socket
  /// is detached but before it finishes closing. Lets a test call [nudge] in
  /// that window and verify no overlapping WebSocket opens.
  @visibleForTesting
  Future<void> Function()? debugBeforeTeardownClose;

  /// Bumped whenever this client changes or stops a connection: any in-flight
  /// snapshot/ops frame from an older socket must not touch the database
  /// after a stop/session switch (SEC-9).
  int _generation = 0;
  String? _replicaRole;
  bool? _replicaAdmin;
  bool _replicaKnown = false;
  int _helloSince = 0;

  /// A rejected op left a row the Hub doesn't have. The saved cursor is 0 for
  /// as long as this is true, so a restart or a reconnect repairs as well.
  bool _repairPending = false;
  String? _inflightBatch;
  Set<String> _inflightOps = const {};
  String? deviceId;
  String? role;
  bool? admin;
  int _helloSentMs = 0;

  void _set(SyncState s) {
    _state = s;
    if (!_states.isClosed) _states.add(s);
  }

  /// Whether [ws] is still the active socket of the current run/generation.
  bool _current(WebSocketChannel? ws, int generation) => _running && ws != null && generation == _generation && identical(_ws, ws);

  // ─────────────────────────────── Lifecycle ───────────────────────────────

  void start() {
    if (_running) return;
    _running = true;
    unawaited(_connect());
  }

  Future<void> stop() async {
    _running = false;
    _generation++;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _teardown();
    // A start() racing the teardown owns the next state; do not overwrite it
    // with idle after the new run has already begun.
    if (!_running) _set(const SyncState(SyncPhase.idle));
  }

  Future<void> dispose() async {
    _disposed = true;
    await stop();
    await _states.close();
    await _ephemeral.close();
  }

  /// Reconnect immediately (app resumed, network came back).
  void nudge() {
    if (!_running || _state.isBlocked) return;
    if (_ws != null) return;
    final tearing = _teardownFuture;
    if (tearing != null) {
      // Wait until the old socket has actually closed before opening the
      // replacement, otherwise teardown and nudge can overlap two sockets.
      unawaited(tearing.whenComplete(() {
        if (!_running || _state.isBlocked || _ws != null || _connecting) return;
        _connectNow();
      }));
      return;
    }
    if (_connecting) return;
    _connectNow();
  }

  void _connectNow() {
    if (!_running || _state.isBlocked || _ws != null || _connecting) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _attempt = 0;
    unawaited(_connect());
  }

  /// The outbox changed: push soon.
  void kick() {
    if (_welcomed && _inflightBatch == null) _enqueue(_pushOutbox);
  }

  /// Sends a telemetry frame now (admin "refresh").
  void sendTelemetry() => _sendTelemetry();

  Future<void> _teardown() {
    final existing = _teardownFuture;
    if (existing != null) return existing;
    late final Future<void> future;
    future = _doTeardown().whenComplete(() {
      if (identical(_teardownFuture, future)) _teardownFuture = null;
    });
    _teardownFuture = future;
    return future;
  }

  void _cancelSessionTimers() {
    _pingTimer?.cancel();
    _pingTimer = null;
    _pongDeadline?.cancel();
    _pongDeadline = null;
    _telemetryTimer?.cancel();
    _telemetryTimer = null;
    _ackDeadline?.cancel();
    _ackDeadline = null;
  }

  Future<void> _doTeardown() async {
    _generation++;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _cancelSessionTimers();
    _welcomed = false;
    _inflightBatch = null;
    _inflightOps = const {};
    final sub = _sub;
    _sub = null;
    final ws = _ws;
    _ws = null;
    final hook = debugBeforeTeardownClose;
    if (hook != null) await hook();
    try {
      await sub?.cancel().timeout(const Duration(seconds: 2));
    } on Object {
      // The old socket is already gone.
    }
    if (ws != null) {
      try {
        // Do not let a peer that never completes the close handshake pin
        // stop()/reset() forever.
        await ws.sink.close(1000).timeout(const Duration(seconds: 2));
      } on Object {
        // already closed or closing timed out
      }
    }
  }

  Future<void> _connect() async {
    if (!_running || _connecting || _ws != null) return;
    _connecting = true;
    var restartAfterStale = false;
    try {
      final tearing = _teardownFuture;
      if (tearing != null) {
        try {
          await tearing;
        } on Object {
          // Teardown already handled the old socket's errors.
        }
        if (!_running) return;
      }
      if (_ws != null) return;
      final generation = ++_generation;
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      _set(_state.copyWith(phase: SyncPhase.connecting, error: null, retryInS: null));
      WebSocketChannel? opening;
      try {
        final ch = opening = WebSocketChannel.connect(api.wsUri);
        await ch.ready.timeout(const Duration(seconds: 12));
        if (!_running || generation != _generation || _ws != null) {
          // A stop()/start() raced while the handshake was pending: this
          // socket belongs to the old run, but the new run still needs one.
          restartAfterStale = _running && !_disposed && generation != _generation;
          await ch.sink.close(1000);
          return;
        }
        // Never leave a previous connection's timers alive beside the new one.
        _cancelSessionTimers();
        _ws = ch;
        _sub = ch.stream.listen(
          (data) => _enqueueFor(ch, () => _onFrame(data)),
          onDone: () => _enqueueFor(ch, () => _onClosed(ch.closeCode, generation)),
          onError: (Object _) => _enqueueFor(ch, () => _onClosed(null, generation)),
          cancelOnError: true,
        );
        final since = await _cursor();
        final replica = await _replicaIdentity();
        if (!_running || generation != _generation || !identical(_ws, ch)) {
          restartAfterStale = _running && !_disposed && generation != _generation;
          return;
        }
        _helloSince = since;
        _replicaRole = replica.$1;
        _replicaAdmin = replica.$2;
        _replicaKnown = replica.$3;
        _helloSentMs = DateTime.now().millisecondsSinceEpoch;
        _send(HelloMsg(token: token, since: since, appVersion: appVersion, platform: platform, role: _replicaRole, admin: _replicaAdmin));
      } on Object catch (e) {
        debugPrint('sync: connect failed: $e');
        if (opening != null && !identical(_ws, opening)) {
          try {
            await opening.sink.close(1000);
          } on Object {
            // never opened
          }
        }
        if (generation != _generation) {
          restartAfterStale = _running && !_disposed;
          return;
        }
        final teardown = _teardown();
        final teardownGeneration = _generation;
        await teardown;
        if (!_running) return;
        if (_generation != teardownGeneration) {
          restartAfterStale = !_disposed;
          return;
        }
        _scheduleReconnect();
      }
    } finally {
      _connecting = false;
      if (restartAfterStale) nudge();
    }
  }

  /// The role/admin the local replica was built under, from the saved replica
  /// record or (once, for devices synced before that key existed) the session.
  Future<(String?, bool?, bool)> _replicaIdentity() async {
    final role = await db.kvGet(replicaRoleKey);
    final admin = await db.kvGet(replicaAdminKey);
    if (role != null && admin != null) return (role, admin == 'true', true);
    return (_sessionRole ?? initialRole, _sessionAdmin ?? initialAdmin, false);
  }

  /// The seq to go on from; 0 asks the Hub for a snapshot. A cursor without
  /// the household's row is a device whose first download failed under an
  /// older version, which went on without it: it starts again.
  Future<int> _cursor() async {
    _forwardCompatRecovery = await _forwardCompatRecoveryReady();
    if (_forwardCompatRecovery) {
      debugPrint('sync: an older build skipped unknown sync data; loading one snapshot to recover it');
      return 0;
    }
    final saved = int.tryParse(await db.kvGet(cursorKey) ?? '') ?? 0;
    if (saved <= 0 || await store.readRow('households', Ids.household) != null) return saved;
    debugPrint('sync: no household at seq $saved; starting again from a snapshot');
    return 0;
  }

  Future<void> _onClosed(int? code, int generation) async {
    if (!_running || generation != _generation || _ws == null) return;
    final teardown = _teardown();
    final teardownGeneration = _generation;
    await teardown;
    // A stop, nudge replacement or newer connection during teardown owns the
    // next state: this close must not schedule a second reconnect timer.
    if (!_running || _generation != teardownGeneration || _ws != null) return;
    if (code == 4401) {
      _set(const SyncState(SyncPhase.unauthorized, error: 'This device was removed from the Hub.'));
      return;
    }
    if (code == 4426) {
      _set(const SyncState(SyncPhase.upgradeRequired, error: 'Update Dearth to keep syncing.'));
      return;
    }
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (!_running || _state.isBlocked || _ws != null || _teardownFuture != null) return;
    _reconnectTimer?.cancel();
    final generation = _generation;
    final base = math.min(30, 1 << math.min(_attempt, 5));
    final delayMs = (base * 1000 * (0.75 + math.Random().nextDouble() * 0.5)).round();
    _attempt++;
    _set(_state.copyWith(phase: SyncPhase.offline, error: null, retryInS: (delayMs / 1000).ceil()));
    _reconnectTimer = Timer(Duration(milliseconds: delayMs), () {
      _reconnectTimer = null;
      // The timer belongs to the generation that scheduled it: a newer
      // connection, stop or nudge cancels it instead of opening a duplicate.
      if (!_running || _state.isBlocked || generation != _generation || _ws != null || _connecting) return;
      unawaited(_connect());
    });
  }

  void _enqueue(Future<void> Function() task) {
    _queue = _queue.then((_) => task()).catchError((Object e, StackTrace st) {
      debugPrint('sync: task failed: $e\n$st');
    });
  }

  /// Queues work for [ch], dropped if that socket is gone by its turn: what
  /// it still had queued must not reach the connection after it.
  void _enqueueFor(WebSocketChannel ch, Future<void> Function() task) => _enqueue(() async {
        if (identical(_ws, ch)) await task();
      });

  void _send(SyncMessage m) {
    final ws = _ws;
    if (ws == null) return;
    try {
      ws.sink.add(m.encode());
    } on Object catch (e) {
      debugPrint('sync: send failed: $e');
    }
  }

  // ─────────────────────────────── Frames ──────────────────────────────────

  Future<void> _onFrame(Object? data) async {
    if (data is! String) return;
    final ws = _ws;
    final generation = _generation;
    if (!_current(ws, generation)) return;
    final SyncMessage msg;
    try {
      msg = await decodeOffThread(SyncMessage.decode, data);
    } on FormatException catch (e) {
      debugPrint('sync: bad frame; reconnecting from the saved cursor: $e');
      if (_current(ws, generation)) await _onClosed(null, generation);
      return;
    }
    if (!_current(ws, generation)) return; // closed while a long one was decoded
    // Nothing but Welcome/error/ping is accepted before a valid welcome
    // (SEC-15): a misbehaving Hub can't run commands before authentication.
    if (!_welcomed && msg is! WelcomeMsg && msg is! ErrorMsg && msg is! PingMsg && msg is! PongMsg) {
      debugPrint('sync: frame ${msg.type} before welcome; reconnecting');
      await _onClosed(null, generation);
      return;
    }
    switch (msg) {
      case WelcomeMsg():
        await _onWelcome(msg, ws, generation);
      case OpsMsg():
        await _applyOps(msg, ws, generation);
      case AckMsg():
        await _onAck(msg, ws, generation);
      case PongMsg():
        _pongDeadline?.cancel();
      case PingMsg():
        _send(const PongMsg());
      case CommandMsg():
        unawaited(_onCommand(msg));
      case EphemeralMsg():
        onEphemeral?.call(msg);
        if (!_ephemeral.isClosed) _ephemeral.add(msg);
      case ErrorMsg():
        if (msg.code == 'unauthorized') {
          _set(SyncState(SyncPhase.unauthorized, error: msg.message));
        } else if (msg.code == 'upgrade_required') {
          _set(SyncState(SyncPhase.upgradeRequired, error: msg.message));
        } else {
          debugPrint('sync: hub error ${msg.code}: ${msg.message}');
        }
      default:
        break;
    }
  }

  Future<void> _onWelcome(WelcomeMsg w, WebSocketChannel? ws, int generation) async {
    if (!_current(ws, generation)) return;
    _welcomed = true;
    deviceId = w.deviceId;
    role = w.role;
    admin = w.admin;
    onWelcome?.call(w);
    _syncClock(w.hubTimeMs);
    // The replica was built under a different role/admin (a Hub role change
    // while this device was away, or a Hub that only refreshes Welcome): its
    // tables and stripped fields must be rebuilt from a snapshot (SEC-15).
    final replicaChanged = _replicaKnown && (_replicaRole != w.role || _replicaAdmin != w.admin);
    // A replica with a saved cursor but no replica record predates identity
    // tracking; one snapshot brings it in line with any role change it missed.
    final unknownReplica = !_replicaKnown && _helloSince > 0;
    if (w.snapshotRequired || replicaChanged || unknownReplica || _forwardCompatRecovery) {
      if (!await _bootstrap(ws, generation)) return;
    } else {
      _set(_state.copyWith(phase: SyncPhase.catchingUp, error: null, retryInS: null));
    }
    if (!_current(ws, generation)) return;
    _attempt = 0; // Only now: a snapshot that keeps failing must back off.
    _pingTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      _send(const PingMsg());
      kick();
      _pongDeadline?.cancel();
      _pongDeadline = Timer(const Duration(seconds: 15), () {
        debugPrint('sync: pong timeout; reconnecting');
        _enqueue(() => _onClosed(null, generation));
      });
    });
    _telemetryTimer = Timer.periodic(const Duration(seconds: 60), (_) => _sendTelemetry());
    _sendTelemetry();
    await _pushOutbox();
  }

  /// Replaces the synced tables with the Hub's snapshot. When that fails, it
  /// closes the socket, retries with backoff and returns false: staying
  /// connected would let the next live op move the cursor past everything
  /// this device never got.
  Future<bool> _bootstrap([WebSocketChannel? socket, int? generation]) async {
    final ws = socket ?? _ws;
    final gen = generation ?? _generation;
    if (!_current(ws, gen)) return false;
    _set(_state.copyWith(phase: SyncPhase.bootstrapping, error: null, retryInS: null));
    final replicaRole = role;
    final replicaAdmin = admin;
    try {
      final snap = await api.snapshot();
      if (!_current(ws, gen)) return false;
      final applied = await _applySnapshot(snap, isCurrent: () => _current(ws, gen), replicaRole: replicaRole, replicaAdmin: replicaAdmin);
      if (!applied) return false;
      _replicaRole = replicaRole;
      _replicaAdmin = replicaAdmin;
      if (replicaRole != null && replicaAdmin != null) _replicaKnown = true;
    } on _StaleSync {
      return false;
    } on Object catch (e) {
      debugPrint('sync: snapshot failed: $e');
      if (_current(ws, gen)) await _onClosed(null, gen);
      return false;
    }
    _repairPending = false;
    if (!_current(ws, gen)) return false; // stopped meanwhile
    _set(_state.copyWith(phase: SyncPhase.live, error: null, retryInS: null));
    return true;
  }

  /// Replaces the synced tables with [snap] inside one transaction, replaying
  /// local outbox intent that the Hub has not acknowledged yet.
  Future<bool> _applySnapshot(
    Map<String, Object?> snap, {
    required bool Function() isCurrent,
    required String? replicaRole,
    required bool? replicaAdmin,
  }) async {
    final seq = (snap['seq'] as num?)?.toInt() ?? 0;
    final tables = <String, List<Map<String, Object?>>>{
      for (final e in (snap['tables'] as Map<String, Object?>? ?? const {}).entries)
        e.key: [for (final r in (e.value as List? ?? const [])) if (r is Map<String, Object?>) r],
    };
    // Local intent replayed after a snapshot must be valid for the role
    // this snapshot was built for: a demoted display must not resurrect
    // hidden tables or PIN hashes, and incompatible outbox ops would only
    // loop through Hub rejection (SEC-15). Incompatible rows are dropped;
    // compatible ones replay unchanged.
    final replayRole = replicaRole ?? _sessionRole ?? initialRole;
    final knownDeviceId = deviceId ?? _sessionDeviceId ?? initialDeviceId;
    var clearForwardCompat = false;
    await db.transaction(() async {
      if (!isCurrent()) throw const _StaleSync();
      // Read pending outbox intent inside the replacement transaction (finding
      // 4): a local Mutator commit after a pre-transaction read used to be
      // wiped by replaceAll without replaying its row.
      final pending = await _pendingOps();
      if (!isCurrent()) throw const _StaleSync();
      clearForwardCompat = _forwardCompatRecovery || await _forwardCompatRecoveryReady();
      final replay = <Op>[];
      final dropped = <String>[];
      final rewritten = <Op>[];
      if (replayRole != null && DeviceRole.isValid(replayRole)) {
        for (final op in pending) {
          final filtered = _replayableOp(op, role: replayRole, deviceId: knownDeviceId);
          if (filtered == null) {
            dropped.add(op.id);
            continue;
          }
          replay.add(filtered);
          if (!identical(filtered, op)) rewritten.add(filtered);
        }
      }
      await store.replaceAll(tables);
      if (!isCurrent()) throw const _StaleSync();
      // Replay local intent that the Hub has not acknowledged yet.
      await store.applyOpsBulk([for (final op in replay) if (store.isSynced(op.table)) op]);
      if (dropped.isNotEmpty) {
        await (db.delete(db.outbox)..where((t) => t.opId.isIn(dropped))).go();
      }
      for (final op in rewritten) {
        await (db.update(db.outbox)..where((t) => t.opId.equals(op.id))).write(OutboxCompanion(opJson: Value(jsonEncode(op.toJson()))));
      }
      await db.kvSet(cursorKey, '$seq');
      if (replicaRole != null && replicaAdmin != null) {
        await db.kvSet(replicaRoleKey, replicaRole);
        await db.kvSet(replicaAdminKey, '$replicaAdmin');
      }
      // One snapshot has now recovered history skipped by an older build.
      if (clearForwardCompat) await db.kvDelete(forwardCompatKey);
      if (!isCurrent()) throw const _StaleSync();
    });
    if (clearForwardCompat) _forwardCompatRecovery = false;
    if (!isCurrent()) return false;
    // Also takes a clock that ran far ahead back to the household's time: the
    // Hub has just rejected its stamps, and would reject every later one.
    final newest = await store.newestStamp();
    if (!isCurrent()) return false;
    if (newest != null) clock.resume(newest);
    return true;
  }

  /// Forces a fresh snapshot from the Hub into the local replica, waiting for
  /// queued sync work first. A Solo restore runs the Hub import through the
  /// admin API, so the local replica catches up asynchronously; callers use
  /// this barrier to wait until the restored household is what the app sees
  /// before acting on profile rows (OPS-9/SEC-1). Works while the socket is
  /// stopped/reconnecting too, as long as the client was not disposed.
  Future<bool> refreshFromHub({Duration timeout = const Duration(seconds: 15)}) async {
    if (_disposed) return false;
    final result = Completer<bool>();
    _enqueue(() async {
      if (_disposed) {
        if (!result.isCompleted) result.complete(false);
        return;
      }
      final generation = _generation;
      bool current() => !_disposed && generation == _generation;
      try {
        final snap = await api.snapshot();
        if (!current()) {
          if (!result.isCompleted) result.complete(false);
          return;
        }
        final replicaRole = role ?? _sessionRole ?? initialRole;
        final replicaAdmin = admin ?? _sessionAdmin ?? initialAdmin;
        final applied = await _applySnapshot(snap, isCurrent: current, replicaRole: replicaRole, replicaAdmin: replicaAdmin);
        if (applied) {
          _replicaRole = replicaRole;
          _replicaAdmin = replicaAdmin;
          if (replicaRole != null && replicaAdmin != null) _replicaKnown = true;
          _repairPending = false;
          if (_running && _welcomed && _ws != null) await _pushOutbox();
        }
        if (!result.isCompleted) result.complete(applied);
      } on _StaleSync {
        if (!result.isCompleted) result.complete(false);
      } on Object catch (e) {
        debugPrint('sync: refresh snapshot failed: $e');
        if (!result.isCompleted) result.complete(false);
      }
    });
    try {
      return await result.future.timeout(timeout);
    } on TimeoutException {
      return false;
    }
  }

  Future<void> _applyOps(OpsMsg m, WebSocketChannel? ws, int generation) async {
    if (!_current(ws, generation)) return;
    if (m.skipped > 0) {
      // A malformed/forward-incompatible op was skipped: the cursor must never
      // move past it. Force a snapshot repair from 0 (SEC-11).
      debugPrint('sync: skipped ${m.skipped} malformed op(s) up to seq ${m.upTo}; repairing from a snapshot');
      _repairPending = true;
      try {
        await db.transaction(() async {
          if (!_current(ws, generation)) throw const _StaleSync();
          await db.kvSet(cursorKey, '0');
          if (!_current(ws, generation)) throw const _StaleSync();
        });
      } on _StaleSync {
        return;
      }
      if (_current(ws, generation)) await _onClosed(null, generation);
      return;
    }
    if (m.ops.isNotEmpty || m.upTo > 0) {
      final seqs = <Op, int>{};
      final skippedTables = <String>{};
      final skippedColumns = <String>{};
      for (final so in m.ops) {
        final h = Hlc.tryParse(so.op.hlc);
        if (h != null) _observe(h);
        final op = so.op;
        // Tables/columns a newer Hub has but this build doesn't know yet are
        // skipped, but the cursor must remember that history is missing so a
        // later build can recover it with one snapshot (finding 10).
        if (!store.isSynced(op.table)) {
          skippedTables.add(op.table);
          continue;
        }
        for (final field in op.fields.keys) {
          if (_isUnknownForwardField(op.table, field)) skippedColumns.add('${op.table}.$field');
        }
        seqs[op] = so.seq;
      }
      try {
        await db.transaction(() async {
          if (!_current(ws, generation)) throw const _StaleSync();
          // One read per table and one batched write per message (SPEC §12.7).
          await store.applyOpsBulk(seqs.keys.toList(), seqOf: (op) => seqs[op]!);
          if (!_current(ws, generation)) throw const _StaleSync();
          if (skippedTables.isNotEmpty || skippedColumns.isNotEmpty) {
            await _recordForwardCompatSkipped(tables: skippedTables, columns: skippedColumns);
            if (!_current(ws, generation)) throw const _StaleSync();
          }
          if (_repairPending) return; // the cursor stays at 0 until the repair
          final current = int.tryParse(await db.kvGet(cursorKey) ?? '') ?? 0;
          if (m.upTo > current) {
            await db.kvSet(cursorKey, '${m.upTo}');
            if (!_current(ws, generation)) throw const _StaleSync();
          }
        });
      } on _StaleSync {
        return;
      }
    }
    if (!_current(ws, generation)) return;
    if (m.live && _state.phase != SyncPhase.live) {
      _set(_state.copyWith(phase: SyncPhase.live, error: null, retryInS: null));
    }
  }

  bool _isUnknownForwardField(String table, String field) {
    if (kSyncSystemColumns.contains(field)) return false;
    return !(store.columnsOf(table).contains(field) && store.isDataColumn(table, field));
  }

  String _storeSchemaSignature() {
    final tables = store.syncedTables.toList()..sort();
    return [
      for (final t in tables) '$t:${(store.columnsOf(t).toList()..sort()).join(',')}',
    ].join(';');
  }

  Map<String, Object?>? _parseForwardCompatMarker(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, Object?>.from(decoded);
    } on FormatException {
      // treat a damaged marker as absent
    }
    return null;
  }

  Future<void> _recordForwardCompatSkipped({required Set<String> tables, required Set<String> columns}) async {
    final old = _parseForwardCompatMarker(await db.kvGet(forwardCompatKey));
    final mergedTables = <String>{
      if (old?['tables'] is List)
        for (final t in old!['tables']! as List)
          if (t is String) t,
      ...tables,
    }.toList()
      ..sort();
    final mergedColumns = <String>{
      if (old?['columns'] is List)
        for (final c in old!['columns']! as List)
          if (c is String) c,
      ...columns,
    }.toList()
      ..sort();
    await db.kvSet(
      forwardCompatKey,
      jsonEncode({
        'app': appVersion,
        'schema': DearthDb.currentSchemaVersion,
        'sig': _storeSchemaSignature(),
        'tables': mergedTables,
        'columns': mergedColumns,
      }),
    );
  }

  Future<bool> _forwardCompatRecoveryReady() async {
    final marker = _parseForwardCompatMarker(await db.kvGet(forwardCompatKey));
    if (marker == null) return false;
    final tables = marker['tables'] is List ? (marker['tables']! as List).whereType<String>().toList() : const <String>[];
    final columns = marker['columns'] is List ? (marker['columns']! as List).whereType<String>().toList() : const <String>[];
    if (tables.isEmpty && columns.isEmpty) return false;
    // Only a build/store that understands every skipped table and column may
    // recover with one snapshot and clear the marker: an app/schema/signature
    // change alone can still lack them, and clearing then would lose the
    // history a later build could have recovered.
    for (final table in tables) {
      if (!store.isSynced(table)) return false;
    }
    for (final entry in columns) {
      final dot = entry.indexOf('.');
      if (dot <= 0) return false;
      final table = entry.substring(0, dot);
      final field = entry.substring(dot + 1);
      if (!store.isSynced(table) || _isUnknownForwardField(table, field)) return false;
    }
    return true;
  }

  /// Stamps ops in the Hub's time when this device's clock is off by more
  /// than a few seconds (the welcome's hub time, plus half the round trip).
  void _syncClock(int hubTimeMs) {
    if (hubTimeMs <= 0) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final offset = hubTimeMs + (now - _helloSentMs) ~/ 2 - now;
    clock.offsetMs = offset.abs() > 5000 ? offset : 0;
    if (clock.offsetMs != 0) debugPrint('sync: device clock is ${offset ~/ 1000}s off the Hub; stamping ops in Hub time');
  }

  void _observe(Hlc h) {
    try {
      clock.observe(h);
    } on ClockDriftException {
      // The Hub validates drift; a far-future stamp from elsewhere must not
      // stall this device.
    }
  }

  // ─────────────────────────────── Outbox ──────────────────────────────────

  static bool _hiddenFromRole(String role, String table, String field) =>
      (role == DeviceRole.kidRoom || role == DeviceRole.custom) && table == 'profiles' && field == 'pin_hash';

  /// [op] as it may be replayed locally under [role], or null when the role
  /// cannot write it (hidden table, Hub-only, non-own `devices` row, or all
  /// fields stripped). Mirrors the Hub's table/field policy (SEC-15).
  Op? _replayableOp(Op op, {required String role, required String? deviceId}) {
    if (!store.isSynced(op.table)) return null;
    final spec = kSyncTables[op.table];
    if (spec == null || spec.hubOnly) return null;
    if (!roleReceivesTable(role, op.table)) return null;
    if (op.table == 'devices') {
      // Before the first Welcome the device id may be unknown yet: never
      // classify a pending own-device settings op as foreign and drop it.
      if (deviceId == null || deviceId.isEmpty) return op;
      final own = op.kind == OpKind.upsert && deviceMayWriteOwnRow(role: role, table: op.table, rowId: op.rowId, deviceId: deviceId, fields: op.fields);
      return own ? op : null;
    }
    if (!roleMayWriteTable(role, spec)) return null;
    if (op.fields.isEmpty) return op;
    final fields = <String, Object?>{};
    for (final entry in op.fields.entries) {
      if (!deviceMayWriteField(spec, entry.key)) continue;
      if (_hiddenFromRole(role, op.table, entry.key)) continue;
      fields[entry.key] = entry.value;
    }
    if (fields.length == op.fields.length) return op;
    if (fields.isEmpty && op.kind != OpKind.delete) return null;
    return Op(id: op.id, table: op.table, rowId: op.rowId, kind: op.kind, fields: fields, hlc: op.hlc, actor: op.actor, schema: op.schema);
  }

  Future<List<Op>> _pendingOps({int? limit}) async {
    final q = db.select(db.outbox)..orderBy([(t) => OrderingTerm.asc(t.seq)]);
    if (limit != null) q.limit(limit);
    final rows = await q.get();
    return [for (final j in await _decodeOpRows(rows)) Op.fromJson(j)];
  }

  /// Decodes queued ops in bounded chunks off the UI isolate when the batch is
  /// large (PERF-5; a reconnect can replay hundreds of ops).
  Future<List<Map<String, Object?>>> _decodeOpRows(List<OutboxEntry> rows) async {
    final jsons = [for (final r in rows) r.opJson];
    final total = jsons.fold<int>(0, (n, s) => n + s.length);
    if (kIsWeb || total <= kDecodeHereMax) return [for (final s in jsons) jsonDecode(s) as Map<String, Object?>];
    const chunk = 100;
    final out = <Map<String, Object?>>[];
    for (var i = 0; i < jsons.length; i += chunk) {
      final part = jsons.sublist(i, math.min(i + chunk, jsons.length));
      out.addAll(await compute(_decodeOpJsonChunk, part));
    }
    return out;
  }

  Future<void> _pushOutbox() async {
    if (!_welcomed || _inflightBatch != null || _ws == null) return;
    final ops = await _pendingOps(limit: maxBatch);
    if (ops.isEmpty) {
      if (_repairPending) await _bootstrap();
      return;
    }
    final batch = newId();
    _inflightBatch = batch;
    _inflightOps = {for (final o in ops) o.id};
    _send(PushMsg(batch: batch, ops: ops));
    _ackDeadline?.cancel();
    final generation = _generation;
    _ackDeadline = Timer(const Duration(seconds: 30), () {
      if (_inflightBatch == batch) {
        debugPrint('sync: ack timeout; reconnecting');
        _enqueue(() => _onClosed(null, generation));
      }
    });
  }

  Future<void> _onAck(AckMsg a, WebSocketChannel? ws, int generation) async {
    if (!_current(ws, generation)) return;
    if (a.batch != _inflightBatch) return;
    _ackDeadline?.cancel();
    final done = {...a.accepted, for (final r in a.rejected) r.opId}.intersection(_inflightOps);
    final rejected = a.rejected.isNotEmpty;
    // With the outbox row gone, the cursor is all that remembers the repair.
    final resetCursor = _repairPending || rejected;
    try {
      await db.transaction(() async {
        if (!_current(ws, generation)) throw const _StaleSync();
        if (done.isNotEmpty) await (db.delete(db.outbox)..where((t) => t.opId.isIn(done))).go();
        if (!_current(ws, generation)) throw const _StaleSync();
        if (resetCursor) await db.kvSet(cursorKey, '0');
        if (!_current(ws, generation)) throw const _StaleSync();
      });
    } on _StaleSync {
      return;
    }
    if (!_current(ws, generation)) return;
    if (rejected) _repairPending = true;
    _inflightBatch = null;
    _inflightOps = const {};
    if (rejected) onRejected?.call(a.rejected);
    await _pushOutbox();
  }

  // ───────────────────────────── Commands etc. ─────────────────────────────

  Future<void> _onCommand(CommandMsg c) async {
    try {
      final data = c.command == 'ping' ? <String, Object?>{'pong': true} : await (onCommand?.call(c.command, c.args) ?? Future.value(<String, Object?>{}));
      _send(CommandResultMsg(id: c.id, ok: true, data: data));
    } on Object catch (e) {
      // Don't disclose error details over the wire (SEC-15).
      debugPrint('sync: command ${c.command} failed: $e');
      _send(CommandResultMsg(id: c.id, ok: false, data: {'error': 'command_failed'}));
    }
  }

  void _sendTelemetry() {
    if (!_welcomed) return;
    _send(TelemetryMsg({'app': appVersion, 'platform': platform, if (clock.offsetMs != 0) 'clockOffsetMs': clock.offsetMs, ...?telemetry?.call()}));
  }
}
