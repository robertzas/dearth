import 'dart:math' as math;

import 'package:meta/meta.dart';

/// Hybrid Logical Clock timestamp (SPEC §8.4.1).
///
/// Encoded as a fixed-width, lexically sortable string:
/// `"{millis:012x}{counter:04x}-{node}"`. Comparing two encoded strings gives
/// the same order as comparing the timestamps, with the node id breaking ties.
@immutable
class Hlc implements Comparable<Hlc> {
  const Hlc(this.millis, this.counter, this.node);

  factory Hlc.zero(String node) => Hlc(0, 0, node);

  static Hlc parse(String packed) {
    if (packed.length < 18 || packed[16] != '-') {
      throw FormatException('Invalid HLC', packed);
    }
    return Hlc(
      int.parse(packed.substring(0, 12), radix: 16),
      int.parse(packed.substring(12, 16), radix: 16),
      packed.substring(17),
    );
  }

  static Hlc? tryParse(String? packed) {
    if (packed == null) return null;
    try {
      return parse(packed);
    } on FormatException {
      return null;
    }
  }

  /// Parses [packed] only when it is the exact canonical encoding of its
  /// value: non-negative millis, counter in range, non-empty node, and
  /// lowercase fixed-width hex so [pack] round-trips byte-for-byte. LWW
  /// compares packed strings, so non-canonical aliases must never enter the
  /// merge/log paths (they would sort differently from their true timestamp).
  static Hlc parseCanonical(String packed) {
    final h = parse(packed);
    if (h.millis < 0 || h.counter < 0 || h.counter > maxCounter || h.node.isEmpty || h.pack() != packed) {
      throw FormatException('Non-canonical HLC', packed);
    }
    return h;
  }

  static Hlc? tryParseCanonical(String? packed) {
    if (packed == null) return null;
    try {
      return parseCanonical(packed);
    } on FormatException {
      return null;
    }
  }

  static const int maxCounter = 0xFFFF;

  final int millis;
  final int counter;
  final String node;

  String pack() =>
      '${millis.toRadixString(16).padLeft(12, '0')}${counter.toRadixString(16).padLeft(4, '0')}-$node';

  @override
  int compareTo(Hlc other) {
    if (millis != other.millis) return millis.compareTo(other.millis);
    if (counter != other.counter) return counter.compareTo(other.counter);
    return node.compareTo(other.node);
  }

  @override
  bool operator ==(Object other) =>
      other is Hlc && other.millis == millis && other.counter == counter && other.node == node;

  @override
  int get hashCode => Object.hash(millis, counter, node);

  @override
  String toString() => pack();
}

/// Thrown when a remote timestamp is implausibly far in the future.
class ClockDriftException implements Exception {
  ClockDriftException(this.remote, this.driftMs);
  final Hlc remote;
  final int driftMs;
  @override
  String toString() => 'ClockDriftException: ${remote.pack()} is ${driftMs}ms ahead';
}

/// A node's clock. [tick] stamps local events; [observe] merges remote stamps.
class HlcClock {
  HlcClock(this.node, {int Function()? wallClock, this.maxDriftMs = 10 * 60 * 1000})
      : _wall = wallClock ?? _systemMs,
        _last = Hlc.zero(node) {
    if (node.isEmpty) throw ArgumentError.value(node, 'node', 'must be non-empty');
  }

  static int _systemMs() => DateTime.now().millisecondsSinceEpoch;

  /// The wall clock this node stamps with (tests inject a simulated day).
  int wallNowMs() => _wall();

  final String node;
  final int maxDriftMs;
  final int Function() _wall;
  Hlc _last;

  /// Added to the wall clock: a device sets it from the Hub's time when its
  /// own clock is wrong. Running fast, the Hub would reject every op as
  /// drift; running slow, every edit would lose to older ones.
  int offsetMs = 0;

  Hlc get last => _last;

  /// Timestamp for a new local event (strictly greater than anything seen).
  Hlc tick() {
    final wall = _wall() + offsetMs;
    if (wall > _last.millis) {
      _last = Hlc(wall, 0, node);
    } else {
      _last = _bump(_last.millis, _last.counter);
    }
    return _last;
  }

  /// Goes on from [newest], the newest stamp in this node's database: a wall
  /// clock behind it would stamp new edits older than the ones already there,
  /// and they would lose. Only moves forward, unless the clock itself is
  /// implausibly far ahead: then its own stamps were the wrong ones.
  void resume(Hlc newest) {
    if (newest.compareTo(_last) > 0 || _last.millis - (_wall() + offsetMs) > maxDriftMs) _last = newest;
  }

  /// Advances the clock past a remote timestamp. Throws [ClockDriftException]
  /// if [remote] is more than [maxDriftMs] ahead of the wall clock, unless this
  /// clock has been there already: then it's the wall clock that is behind.
  void observe(Hlc remote) {
    final wall = _wall() + offsetMs;
    final limit = wall + maxDriftMs;
    if (remote.millis - wall > maxDriftMs && remote.millis > _last.millis) {
      throw ClockDriftException(remote, remote.millis - wall);
    }
    final ms = math.max(wall, math.max(_last.millis, remote.millis));
    final next = switch (ms) {
      _ when ms == _last.millis && ms == remote.millis => _bump(ms, math.max(_last.counter, remote.counter)),
      _ when ms == _last.millis => _bump(ms, _last.counter),
      _ when ms == remote.millis => _bump(ms, remote.counter),
      _ => Hlc(ms, 0, node),
    };
    // A stamp exactly on the drift boundary can still overflow its counter into
    // the next millisecond; reject it instead of pushing the local clock (and
    // every later local stamp this device sends) past maxDriftMs (finding 9).
    if (next.millis > limit && next.millis > _last.millis) {
      throw ClockDriftException(remote, next.millis - wall);
    }
    _last = next;
  }

  Hlc _bump(int millis, int counter) =>
      counter >= Hlc.maxCounter ? Hlc(millis + 1, 0, node) : Hlc(millis, counter + 1, node);
}
