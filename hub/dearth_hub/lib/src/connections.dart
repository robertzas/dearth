import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'auth.dart';
import 'bounded_web_socket.dart';
import 'kernel.dart';

/// Test hook run inside a device session's frame queue right before
/// [HubKernel.accept]; lets shutdown tests hold an in-flight push transaction.
FutureOr<void> Function(DeviceIdentity device, List<Op> ops)? debugBeforeAccept;

final _log = Logger('connections');

/// A standalone archive ships a `VERSION` file beside `bin/` (the package job
/// and build_all.sh write it); the Docker image sets DEARTH_VERSION instead.
/// Anything else is a development build, which never updates by itself.
String _bundleVersion() {
  try {
    final exe = File(Platform.resolvedExecutable);
    final file = File('${exe.parent.parent.path}${Platform.pathSeparator}VERSION');
    if (file.existsSync()) {
      final value = file.readAsStringSync().trim();
      if (value.isNotEmpty) return value;
    }
  } catch (_) {}
  return '';
}

final String hubVersion = [_bundleVersion(), Platform.environment['DEARTH_VERSION'] ?? ''].firstWhere((v) => v.isNotEmpty, orElse: () => '0.1.0-dev');

/// The most ops one push may carry (twice what a device sends).
const int maxPushOps = 1000;

/// Hard cap on one WebSocket frame/message from a device (finding 8). A full push
/// is at most 500 ops; 8 MiB leaves ample room while bounding pre-auth memory
/// before JSON decoding. Dart's default WebSocket payload limit is effectively
/// unlimited, so [ConnectionHub.handler] passes this to the frame parser.
const int maxWsFrameBytes = 8 << 20;

/// Frames/bytes a session may queue behind an in-flight frame (finding 8).
const int maxQueuedFrames = 8;
const int maxQueuedBytes = maxWsFrameBytes * 2;

/// Bounds on one push op's fields before kernel validation (finding 8).
const int maxOpFields = 128;
const int maxPushFieldBytes = 1 << 20;

/// Bounds on the telemetry snapshot stored for the Devices view (FR-ADM-01):
/// the map is exposed through admin status, so a device cannot grow it without
/// limit (finding 8).
const int maxTelemetryKeys = 64;
const int maxTelemetryBytes = 16 << 10;

/// The most live ops the Hub holds for one device that is still catching up.
const int maxBufferedOps = 5000;

/// A cursor further behind than this gets a snapshot instead of an unbounded
/// catch-up stream poured into the socket (HUB-3).
const int maxCatchUpOps = 20000;

/// All live device WebSockets (SPEC §8.4.3, §8.6).
class ConnectionHub {
  ConnectionHub(this.kernel, this.auth, {this.maxBuffered = maxBufferedOps}) {
    kernel.addListener(_onOps);
  }

  final HubKernel kernel;
  final HubAuth auth;

  /// See [maxBufferedOps] (tests lower it).
  final int maxBuffered;
  final Set<DeviceSession> _sessions = {};
  final Set<Future<void>> _frames = {};

  /// Latest telemetry per device id (SPEC FR-ADM-01).
  final Map<String, Map<String, Object?>> telemetry = {};
  final Map<String, Completer<CommandResultMsg>> _pending = {};

  Iterable<DeviceSession> get sessions => _sessions.where((s) => s.identity != null);
  bool isOnline(String deviceId) => sessions.any((s) => s.identity!.deviceId == deviceId);

  Handler get handler => boundedWebSocketHandler(
        (WebSocketChannel channel) {
          final s = DeviceSession(this, channel);
          _sessions.add(s);
          s.start();
        },
        maxPayloadLength: maxWsFrameBytes,
        pingInterval: const Duration(seconds: 25),
      );

  void _onOps(List<SeqOp> ops, DeviceIdentity origin) {
    for (final s in List.of(_sessions)) {
      final id = s.identity;
      if (id == null) continue;
      // A role change or revocation committed in auth (the synced devices
      // row, which only the Hub/admin writes) must fence the old socket
      // before this batch — including the devices op itself — reaches it.
      var fence = false;
      for (final o in ops) {
        final op = o.op;
        if (op.table != 'devices' || op.rowId != id.deviceId) continue;
        final deleted = op.fields['deleted'];
        if (op.kind == OpKind.delete || deleted == true || deleted == 1) {
          fence = true;
          break;
        }
        final role = op.fields['role'];
        if (role is String && role != id.role) {
          fence = true;
          break;
        }
      }
      if (fence) {
        s.fence();
        continue;
      }
      s.deliver(ops);
    }
  }

  void _closed(DeviceSession s) => _sessions.remove(s);

  void _trackFrame(Future<void> frame) {
    _frames.add(frame);
    unawaited(
      frame.whenComplete(() {
        _frames.remove(frame);
      }).catchError((Object _) {}),
    );
  }

  Future<void> _drainFrames() async {
    while (_frames.isNotEmpty) {
      await Future.wait(List.of(_frames));
    }
  }

  /// Sends a remote command (wake, sleep, reload, screenshot…) and awaits the
  /// device's result. Null when the device is offline or times out.
  Future<CommandResultMsg?> command(String deviceId, String command, {Map<String, Object?> args = const {}, Duration timeout = const Duration(seconds: 20)}) async {
    final targets = sessions.where((s) => s.identity!.deviceId == deviceId).toList();
    if (targets.isEmpty) return null;
    final id = newId();
    final c = Completer<CommandResultMsg>();
    _pending[id] = c;
    targets.last.send(CommandMsg(id: id, command: command, args: args));
    try {
      return await c.future.timeout(timeout);
    } on TimeoutException {
      return null;
    } finally {
      _pending.remove(id);
    }
  }

  /// Broadcasts a non-persisted message to every (matching) device.
  void ephemeral(String channel, Map<String, Object?> data, {bool Function(DeviceIdentity)? where}) {
    final msg = EphemeralMsg(channel, data);
    for (final s in sessions) {
      if (where == null || where(s.identity!)) s.send(msg);
    }
  }

  void _commandResult(CommandResultMsg m) => _pending.remove(m.id)?.complete(m);

  /// Drops every session of [deviceId] (revoked tokens; SPEC §9.2).
  Future<void> disconnect(String deviceId) async {
    // Fence delivery synchronously, before the awaited auth cleanup: from the
    // moment revocation commits the old socket must receive no live op.
    final targets = [for (final s in List.of(_sessions)) if (s.identity?.deviceId == deviceId) s];
    for (final s in targets) {
      s.fence();
    }
    await auth.clearSnapshotRequired(deviceId);
    for (final s in targets) {
      s.send(const ErrorMsg('unauthorized', 'This device was removed from the Hub'));
    }
    await Future.wait([for (final s in targets) s.close(4401, 'revoked')]);
  }

  /// Persists [deviceId]'s next-hello snapshot requirement (an admin role or
  /// admin change, or enrollment/replaces; SEC-15). Works whether the device
  /// is online or offline, and survives a Hub restart.
  Future<void> markSnapshotRequired(String deviceId) => auth.markSnapshotRequired(deviceId);

  /// Refreshes the cached role/admin of every session of [deviceId] and makes
  /// it reconnect with a fresh Welcome (after an admin role change, SPEC §9.2).
  /// Close code 4001 is retryable, unlike 4401: it is not an unpaired device.
  Future<void> refreshDevice(String deviceId) async {
    final targets = [for (final s in List.of(_sessions)) if (s.identity?.deviceId == deviceId) s];
    if (targets.isEmpty) return;
    // Stop old-role delivery before reading auth or awaiting any marker write:
    // a concurrent op in that window must not reach the superseded session.
    for (final s in targets) {
      s.fence();
    }
    final row = await auth.device(deviceId);
    if (row == null || row.revokedMs != null) {
      await disconnect(deviceId);
      return;
    }
    final fresh = DeviceIdentity(deviceId: row.deviceId, role: row.role, admin: row.admin, name: row.name);
    if (targets.any((s) => s.identity != null && (s.identity!.role != fresh.role || s.identity!.admin != fresh.admin))) {
      await auth.ensureSnapshotRequired(deviceId, role: fresh.role, admin: fresh.admin);
    }
    for (final s in targets) {
      s.identity = fresh;
      s.send(const ErrorMsg('reconnect', 'This device’s access changed; reconnecting'));
    }
    await Future.wait([for (final s in targets) s.close(4001, 'access changed')]);
  }

  Future<void> closeAll({Duration timeout = const Duration(seconds: 3)}) async {
    final sessions = List.of(_sessions);
    var settled = false;
    final warning = Timer(timeout, () {
      if (!settled) _log.warning('Still closing/draining ${sessions.length} WebSocket session(s) before stopping');
    });
    try {
      // Socket close itself is bounded by [timeout], but draining in-flight
      // frame handlers is not abandoned: a PushMsg may still be inside the
      // kernel transaction, and the caller closes the database right after
      // this returns (HUB-2).
      final closes = Future.wait([for (final s in sessions) s.close(1000, 'hub shutting down', timeout: timeout)]);
      await closes;
      // Sessions that disconnected on their own were removed from _sessions
      // while their frame queue could still be writing; drain those too.
      await _drainFrames();
    } finally {
      settled = true;
      warning.cancel();
    }
  }
}

/// One device WebSocket.
class DeviceSession {
  DeviceSession(this.hub, this.channel);

  final ConnectionHub hub;
  final WebSocketChannel channel;
  DeviceIdentity? identity;
  StreamSubscription<Object?>? _sub;
  Timer? _helloTimer;
  bool _catchingUp = true;
  final List<SeqOp> _buffer = [];
  int _sentUpTo = 0;
  bool _closed = false;
  /// Set synchronously when access changes or is revoked: `deliver` stops
  /// buffering/sending while the socket may still receive its final error and
  /// close frame.
  bool _fenced = false;
  int _fenceGeneration = 0;
  Future<void>? _closing;
  Future<void> _queue = Future.value();
  int _queuedFrames = 0;
  int _queuedBytes = 0;

  HubKernel get kernel => hub.kernel;

  void start() {
    _helloTimer = Timer(const Duration(seconds: 10), () => close(4408, 'hello timeout'));
    _sub = channel.stream.listen(
      (data) {
        if (_closed) return;
        final bytes = _frameBytes(data);
        if (data is! String) {
          // Sync frames are JSON text; ignore binary without queueing memory.
          if (bytes > maxWsFrameBytes) unawaited(close(1009, 'message too large'));
          return;
        }
        if (bytes > maxWsFrameBytes) {
          _log.warning('Device session sent an oversized frame (over $maxWsFrameBytes bytes); closing');
          unawaited(close(1009, 'message too large'));
          return;
        }
        if (_queuedFrames >= maxQueuedFrames || _queuedBytes + bytes > maxQueuedBytes) {
          _log.warning('Device session queued too many frames; closing');
          unawaited(close(1009, 'too many queued frames'));
          return;
        }
        _queuedFrames++;
        _queuedBytes += bytes;
        // Serialize frames per session (HUB-3): a pipelined hello+push must
        // run in order, and two pushes must not interleave transactions.
        final frame = _queue.then((_) => _onFrame(data)).catchError((Object e, StackTrace st) {
          _log.warning('Session frame failed: $e', e, st);
        }).whenComplete(() {
          _queuedFrames--;
          _queuedBytes -= bytes;
        });
        _queue = frame;
        hub._trackFrame(frame);
      },
      onDone: _onClosed,
      onError: (Object _) => _onClosed(),
      cancelOnError: true,
    );
  }

  /// Completes when the frames already accepted by this session have run.
  Future<void> get drained => _queue;

  void send(SyncMessage m) {
    if (_closed) return;
    try {
      channel.sink.add(m.encode());
    } on Object catch (e) {
      _log.fine('send failed: $e');
    }
  }

  Future<void> close(int code, String reason, {Duration timeout = const Duration(seconds: 3)}) =>
      _closing ??= _close(code, reason, timeout);

  /// Stops live-op delivery immediately (before any awaited auth read), while
  /// keeping the socket able to send its final reconnect/unauthorized error.
  void fence() {
    if (_fenced) return;
    _fenced = true;
    _fenceGeneration++;
    _buffer.clear();
  }

  Future<void> _close(int code, String reason, Duration timeout) async {
    _closed = true;
    _buffer.clear();
    _helloTimer?.cancel();
    try {
      await _sub?.cancel().timeout(timeout);
    } on Object {
      // The socket is already gone.
    }
    _sub = null;
    try {
      await channel.sink.close(code, reason).timeout(timeout);
    } on Object catch (e) {
      _log.fine('close failed: $e');
    }
    // Wait for frames that were already inside the per-session queue (for
    // example an in-flight PushMsg transaction). Closing the database before
    // this settles would interrupt a write (HUB-2).
    await _queue;
    hub._closed(this);
  }

  void _onClosed() {
    if (_closed) return;
    _closed = true;
    _buffer.clear();
    _helloTimer?.cancel();
    hub._closed(this);
    if (identity != null) _log.info('Device ${identity!.name} (${identity!.deviceId}) disconnected');
  }

  Future<void> _onFrame(Object? data) async {
    if (data is! String) return;
    if (_utf8BytesExceeds(data, maxWsFrameBytes)) {
      unawaited(close(1009, 'message too large'));
      return;
    }
    SyncMessage msg;
    try {
      msg = SyncMessage.decode(data);
    } on FormatException catch (e) {
      send(ErrorMsg('bad_frame', e.message));
      return;
    }
    if (identity == null) {
      if (msg is HelloMsg) {
        await _hello(msg);
      } else {
        send(const ErrorMsg('hello_required', 'Send hello first'));
        // Do not await close() from inside a frame handler: close() drains
        // this session's queue, which includes the frame currently running.
        unawaited(close(4400, 'hello required'));
      }
      return;
    }
    switch (msg) {
      case PushMsg(:final batch, :final ops):
        // Re-resolve the device's current identity on every push: a role or
        // admin change (or revocation) must apply even before the socket
        // reconnects (SPEC §8.4.4, §9.2).
        final current = await _refreshIdentity();
        if (current == null) {
          send(const ErrorMsg('unauthorized', 'Unknown or revoked device token'));
          unawaited(close(4401, 'unauthorized'));
          return;
        }
        // Devices send at most SyncClient.maxBatch (500) a frame; a bigger one
        // is a broken or hostile client, refused before it holds the write
        // transaction or runs per-op validation.
        if (ops.length > maxPushOps) {
          send(AckMsg(batch: batch, accepted: const [], rejected: [for (final o in ops) Rejection(o.id, 'too_large')]));
          return;
        }
        final oversized = <Rejection>[];
        final allowed = <Op>[];
        for (final op in ops) {
          if (_opTooLarge(op)) {
            oversized.add(Rejection(op.id, 'too_large'));
          } else {
            allowed.add(op);
          }
        }
        if (allowed.isEmpty && oversized.isNotEmpty) {
          send(AckMsg(batch: batch, accepted: const [], rejected: oversized));
          return;
        }
        final fenceGeneration = _fenceGeneration;
        final hook = debugBeforeAccept;
        if (hook != null) await hook(current, allowed);
        // A demotion/revocation requested while this frame was held must not
        // commit its stale-identity writes; the socket is closing/reconnecting.
        if (_fenceGeneration != fenceGeneration) return;
        final (accepted, rejected) = await kernel.accept(current, allowed);
        send(AckMsg(batch: batch, accepted: accepted, rejected: [...oversized, ...rejected]));
      case TelemetryMsg():
        final candidate = {...msg.data, 'receivedMs': DateTime.now().millisecondsSinceEpoch};
        if (msg.data.length + 1 > maxTelemetryKeys || _jsonBytesExceeds(candidate, maxTelemetryBytes)) {
          send(const ErrorMsg('too_large', 'Telemetry payload is too large'));
          return;
        }
        hub.telemetry[identity!.deviceId] = candidate;
        // Queued in the frame chain so ConnectionHub.closeAll waits for it
        // before the database can be closed (HUB-2).
        await hub.auth.touch(identity!.deviceId);
      case CommandResultMsg():
        hub._commandResult(msg);
      case PingMsg():
        send(const PongMsg());
      default:
        break;
    }
  }

  /// The identity auth currently holds for this session's device, or null if
  /// it was revoked. Refreshing keeps role/admin enforcement current.
  Future<DeviceIdentity?> _refreshIdentity() async {
    final id = identity;
    if (id == null) return null;
    final row = await hub.auth.device(id.deviceId);
    if (row == null || row.revokedMs != null) return null;
    final fresh = DeviceIdentity(deviceId: row.deviceId, role: row.role, admin: row.admin, name: row.name);
    identity = fresh;
    return fresh;
  }

  Future<void> _hello(HelloMsg h) async {
    final id = await hub.auth.deviceForToken(h.token);
    if (id == null) {
      send(const ErrorMsg('unauthorized', 'Unknown or revoked device token'));
      unawaited(close(4401, 'unauthorized'));
      return;
    }
    if (h.schema != kSchemaMajor) {
      send(const ErrorMsg('upgrade_required', 'Hub speaks schema $kSchemaMajor; update the app'));
      unawaited(close(4426, 'upgrade required'));
      return;
    }
    _helloTimer?.cancel();
    identity = id;
    await hub.auth.touch(id.deviceId);
    final maxSeq = await kernel.maxSeq();
    final minSeq = await kernel.minSeq();
    // A display that has seen more than the Hub holds means the Hub went back
    // (restored from a backup, SPEC §8.7): it reloads from the Hub, or it
    // would skip every new change until the Hub's counter passed its own.
    // A cursor too far behind gets one bounded snapshot instead of endless
    // catch-up pages poured into the socket (HUB-3).
    final tooFar = h.since > 0 && maxSeq - h.since > maxCatchUpOps;
    // A cursor at 0 means "never bootstrapped / repair requested". Always
    // answer it with a snapshot: an empty op_log (compacted, restored or a
    // seeded row) has maxSeq == 0 but still holds household rows, and a
    // device that stays live with an empty replica would never converge.
    //
    // A role/admin change also forces a snapshot (SEC-15): a promoted device
    // never received the tables its old role hid, and a demoted device still
    // holds the rows and PIN hashes it must no longer keep. The persisted
    // marker stores the target identity and served snapshot seq/epoch; it is
    // cleared only when this hello proves the device applied that snapshot:
    // a served snapshot seq at or before this cursor. A client-claimed replica
    // identity cannot clear it, and a dropped fetch keeps forcing another
    // snapshot.
    final replicaMismatch = (h.role != null && h.role != id.role) || (h.admin != null && h.admin != id.admin);
    final marker = await hub.auth.snapshotMarker(id.deviceId);
    if (marker != null) {
      final targetMatches = !marker.hasTarget || marker.matches(id.role, id.admin);
      final seq = marker.snapshotSeq;
      final cursorProves = seq != null && h.since >= seq;
      if (targetMatches && cursorProves) {
        await hub.auth.clearSnapshotRequired(id.deviceId, role: id.role, admin: id.admin, epoch: marker.epoch);
      }
    }
    final forced = await hub.auth.snapshotRequired(id.deviceId);
    final needsSnapshot = h.since <= 0 || h.since > maxSeq || (minSeq > 1 && h.since < minSeq - 1) || tooFar || replicaMismatch || forced;
    send(WelcomeMsg(
      deviceId: id.deviceId,
      role: id.role,
      admin: id.admin,
      seq: maxSeq,
      hubTimeMs: DateTime.now().millisecondsSinceEpoch,
      snapshotRequired: needsSnapshot,
      hubVersion: hubVersion,
    ));
    _log.info('Device ${id.name} (${id.role}) connected, since=${h.since}${needsSnapshot ? ' → snapshot' : ''}');
    if (needsSnapshot) {
      _sentUpTo = maxSeq;
      _catchingUp = false;
      return;
    }
    var cursor = h.since;
    while (true) {
      final end = await kernel.pageEnd(cursor);
      if (_closed) return; // hung up, or too far behind (see [deliver])
      if (end == null) break;
      final ops = await kernel.opsSince(cursor, role: id.role);
      send(OpsMsg(ops: ops, upTo: end));
      cursor = end;
    }
    final pending = [
      for (final o in _buffer)
        if (o.seq > cursor && roleReceivesTable(id.role, o.op.table))
          if (kernel.visibleOpForRole(id.role, o.op) case final op?) SeqOp(o.seq, op),
    ];
    final upTo = _buffer.isEmpty ? cursor : math.max(cursor, _buffer.map((o) => o.seq).reduce(math.max));
    _buffer.clear();
    _catchingUp = false;
    _sentUpTo = upTo;
    send(OpsMsg(ops: pending, upTo: upTo, live: true));
  }

  void deliver(List<SeqOp> ops) {
    final id = identity;
    if (_closed || _fenced || id == null || ops.isEmpty) return;
    if (_catchingUp) {
      // Every op is in the log, so a device this far behind loses nothing by
      // starting over: it reconnects and catches up from the cursor it saved.
      // The socket gives no count of the bytes it hasn't sent, so this bounds
      // the Hub's own buffer only.
      if (_buffer.length + ops.length > hub.maxBuffered) {
        _log.warning('Device ${id.name} (${id.deviceId}) fell too far behind while catching up; closing its connection');
        unawaited(close(4413, 'too far behind'));
        return;
      }
      _buffer.addAll(ops);
      return;
    }
    final upTo = ops.map((o) => o.seq).reduce(math.max);
    if (upTo <= _sentUpTo) return;
    final visible = [
      for (final o in ops)
        if (o.seq > _sentUpTo && roleReceivesTable(id.role, o.op.table))
          if (kernel.visibleOpForRole(id.role, o.op) case final op?) SeqOp(o.seq, op),
    ];
    _sentUpTo = upTo;
    send(OpsMsg(ops: visible, upTo: upTo, live: true));
  }
}

bool _opTooLarge(Op op) {
  if (op.fields.length > maxOpFields) return true;
  for (final value in op.fields.values) {
    if (value is String && _utf8BytesExceeds(value, maxPushFieldBytes)) return true;
  }
  return false;
}

bool _jsonBytesExceeds(Object? value, int max) {
  final encoded = jsonEncode(value);
  return encoded.length > max || utf8.encode(encoded).length > max;
}

bool _utf8BytesExceeds(String value, int max) {
  // UTF-8 never takes fewer bytes than UTF-16 code units, so this avoids
  // encoding obviously oversized values.
  if (value.length > max) return true;
  return utf8.encode(value).length > max;
}

int _frameBytes(Object? data) {
  if (data is String) return _utf8BytesExceeds(data, maxWsFrameBytes) ? maxWsFrameBytes + 1 : utf8.encode(data).length;
  if (data is List<int>) return data.length;
  return 0;
}
