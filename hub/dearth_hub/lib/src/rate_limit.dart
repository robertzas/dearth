import 'dart:io';

import 'package:shelf/shelf.dart';

class _Hit {
  const _Hit(this.at, this.token);
  final int at;
  final int token;
}

/// One reserved attempt in a [RateLimiter]. [refund] releases only this exact
/// attempt, so a concurrent success cannot erase another caller's failure hit
/// (SEC-10).
class RateReservation {
  RateReservation._(this._limiter, this._key, this._token);
  RateReservation.unlimited()
    : _limiter = null,
      _key = null,
      _token = null;

  final RateLimiter? _limiter;
  final String? _key;
  final int? _token;
  bool _refunded = false;

  void refund() {
    final limiter = _limiter;
    final key = _key;
    final token = _token;
    if (_refunded || limiter == null || key == null || token == null) return;
    _refunded = true;
    limiter._refundToken(key, token);
  }
}

/// Attempts per caller in a sliding window, for the unauthenticated edges
/// (pairing, the admin password). The 8-character pairing code and PBKDF2
/// make guessing slow already; this makes it hopeless, and keeps one caller
/// from filling the pairings table.
class RateLimiter {
  RateLimiter(this.max, this.window, {int Function()? now}) : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  final int max;
  final Duration window;
  final int Function() _now;
  final Map<String, List<_Hit>> _hits = {};
  int _nextToken = 0;

  List<_Hit> _recent(String key) {
    final cutoff = _now() - window.inMilliseconds;
    final list = _hits[key];
    if (list == null) return const [];
    list.removeWhere((h) => h.at <= cutoff);
    if (list.isEmpty) _hits.remove(key);
    return list;
  }

  /// Whether [key] has used up its attempts. A null key (this machine) is
  /// never limited: local scripts and the Hub built into the app.
  bool blocked(String? key) => key != null && _recent(key).length >= max;

  /// Number of live attempts currently held for [key].
  int count(String? key) => key == null ? 0 : _recent(key).length;

  /// Reserves one attempt for [key] and returns a token that [refund] can
  /// target. A null key is exempt and gets a no-op reservation.
  RateReservation reserve(String? key) {
    if (key == null) return RateReservation.unlimited();
    final now = _now();
    final cutoff = now - window.inMilliseconds;
    final list = _hits.putIfAbsent(key, () => []);
    list.removeWhere((h) => h.at <= cutoff);
    final token = ++_nextToken;
    list.add(_Hit(now, token));
    // Forget idle callers so the map can't grow without end.
    if (_hits.length > 10000) {
      _hits.removeWhere((_, entries) {
        entries.removeWhere((h) => h.at <= cutoff);
        return entries.isEmpty;
      });
    }
    return RateReservation._(this, key, token);
  }

  void hit(String? key) {
    reserve(key);
  }

  void _refundToken(String key, int token) {
    final list = _hits[key];
    if (list == null) return;
    list.removeWhere((h) => h.token == token);
    if (list.isEmpty) _hits.remove(key);
  }

  /// A bounded, non-rejecting backoff once the global backstop is exceeded.
  /// Distributed guessing gets slower without letting a botnet lock out the
  /// household's legitimate callers (SEC-8/SEC-10).
  Duration backoffDelay(String? key, {Duration base = const Duration(milliseconds: 50), Duration cap = const Duration(seconds: 2)}) {
    if (key == null) return Duration.zero;
    final n = _recent(key).length;
    if (n < max) return Duration.zero;
    final over = n - max + 1;
    final ms = base.inMilliseconds * over;
    return Duration(milliseconds: ms > cap.inMilliseconds ? cap.inMilliseconds : ms);
  }

  /// Awaits [backoffDelay] without blocking the event loop.
  Future<void> waitBackoff(String? key, {Duration base = const Duration(milliseconds: 50), Duration cap = const Duration(seconds: 2)}) async {
    final delay = backoffDelay(key, base: base, cap: cap);
    if (delay > Duration.zero) await Future<void>.delayed(delay);
  }

  /// Local owner clear path (admin route / reset helper): clears every
  /// caller's and the global bucket's attempts.
  void reset() => _hits.clear();
}

const int _maxForwardedHeaderLength = 4096;

/// Conservative shared buckets for loopback proxies whose forwarded headers
/// are untrusted (SEC-8): never the attacker-chosen address, never unlimited.
const String _untrustedForwardedKey = 'forwarded:untrusted';
const String _untrustedProxyKey = 'loopback-proxy';

/// Parses one forwarded hop: trims quotes, brackets and ports, returns a
/// canonical IP string only when it is a real address.
String? _parseForwardedIp(String input) {
  var s = input.trim();
  if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) s = s.substring(1, s.length - 1).trim();
  if (s.isEmpty) return null;
  if (s.startsWith('[')) {
    final end = s.indexOf(']');
    if (end <= 1) return null;
    final tail = s.substring(end + 1);
    if (tail.isNotEmpty && !RegExp(r'^:\d+$').hasMatch(tail)) return null;
    return _validIp(s.substring(1, end));
  }
  final v4 = RegExp(r'^(\d{1,3}(?:\.\d{1,3}){3})(?::\d+)?$').firstMatch(s);
  if (v4 != null) return _validIp(v4.group(1)!);
  if (s.contains(':')) {
    if (s.contains('%')) return null;
    return _validIp(s);
  }
  return null;
}

String? _validIp(String raw) {
  final ip = InternetAddress.tryParse(raw);
  return ip?.address;
}

/// Walks a forwarded chain right-to-left, skipping configured trusted proxy
/// hops, and returns the first untrusted address: the one appended by the
/// nearest trusted proxy (SEC-8). Client-supplied leftmost entries are never
/// trusted. If every hop is trusted, returns the leftmost valid address so the
/// caller still gets a bounded key rather than the unlimited loopback one.
String? _pickRightToLeft(Iterable<String> rawEntries, List<String> trustedProxies) {
  final entries = rawEntries.toList();
  String? leftmost;
  for (var i = entries.length - 1; i >= 0; i--) {
    final ip = _parseForwardedIp(entries[i]);
    if (ip == null) continue;
    leftmost ??= ip;
    if (!trustedProxies.any((cidr) => _matchesCidr(ip, cidr))) return ip;
  }
  return leftmost;
}

bool _hasForwardedHeaders(Request r) => r.headers.containsKey('x-forwarded-for') || r.headers.containsKey('forwarded');

String? _trustedForwarded(Request r, List<String> trustedProxies) {
  final xff = r.headers['x-forwarded-for'];
  if (xff != null) {
    if (xff.length > _maxForwardedHeaderLength) return null;
    return _pickRightToLeft(xff.split(','), trustedProxies);
  }
  final fwd = r.headers['forwarded'];
  if (fwd != null) {
    if (fwd.length > _maxForwardedHeaderLength) return null;
    final values = <String>[];
    // `for=` may be quoted and follow another parameter in the same element.
    final re = RegExp(r'(?:^|[,;])\s*for\s*=\s*(?:"([^"]*)"|([^;,\s]+))', caseSensitive: false);
    for (final m in re.allMatches(fwd)) {
      final v = m.group(1) ?? m.group(2);
      if (v != null) values.add(v);
    }
    return _pickRightToLeft(values, trustedProxies);
  }
  return null;
}

/// The caller's address, or null for loopback (local scripts and the Hub
/// built into the app are exempt). Missing connection info gets a non-null
/// fallback key so adapters and tests can't silently disable rate limiting.
///
/// Forwarded headers (`X-Forwarded-For`, `Forwarded`) are honoured only when
/// the direct peer is listed in [HubConfig.trustedProxies] (SEC-8/OPS-10).
String? callerKey(Request r, {List<String> trustedProxies = const []}) {
  final info = r.context['shelf.io.connection_info'];
  if (info is! HttpConnectionInfo) return 'unknown';
  final address = info.remoteAddress;
  final peer = address.address;
  final trustedPeer = trustedProxies.isNotEmpty && trustedProxies.any((cidr) => _matchesCidr(peer, cidr));
  if (trustedPeer) {
    final forwarded = _trustedForwarded(r, trustedProxies);
    if (forwarded != null) return forwarded;
    // Forwarded header present but malformed / too long: fall back to the
    // peer's own key (never the unlimited loopback null when a proxy is
    // involved, and never an attacker-supplied address).
    if (_hasForwardedHeaders(r)) return address.isLoopback ? _untrustedProxyKey : peer;
    return address.isLoopback ? null : peer;
  }
  if (address.isLoopback) {
    // A same-host reverse proxy without DEARTH_TRUSTED_PROXIES would make
    // every internet client look like loopback and bypass all per-caller
    // limits (SEC-8). Direct local calls (no forwarded header) stay exempt
    // for scripts and the built-in Solo Hub; proxied ones share a bucket.
    return _hasForwardedHeaders(r) ? _untrustedForwardedKey : null;
  }
  return peer;
}

const _callerContextKey = 'dearth.callerKey';

/// Middleware that resolves the caller once per request (with trusted-proxy
/// support) and stores it in the request context.
Middleware callerKeyMiddleware(List<String> trustedProxies) =>
    (inner) => (request) async {
      final key = callerKey(request, trustedProxies: trustedProxies);
      return inner(key == null ? request : request.change(context: {_callerContextKey: key}));
    };

/// The caller key resolved by [callerKeyMiddleware], or a direct lookup.
String? requestCallerKey(Request r, {List<String> trustedProxies = const []}) => r.context[_callerContextKey] as String? ?? callerKey(r, trustedProxies: trustedProxies);

bool _matchesCidr(String address, String cidr) {
  final parts = cidr.split('/');
  final ip = InternetAddress.tryParse(address);
  final net = InternetAddress.tryParse(parts[0]);
  if (ip == null || net == null || ip.type != net.type) return false;
  final bits = parts.length == 2 ? int.tryParse(parts[1]) : (ip.type == InternetAddressType.IPv4 ? 32 : 128);
  if (bits == null) return false;
  final a = ip.rawAddress, b = net.rawAddress;
  var remaining = bits;
  for (var i = 0; i < a.length && remaining > 0; i++) {
    final take = remaining >= 8 ? 8 : remaining;
    final mask = (0xFF << (8 - take)) & 0xFF;
    if ((a[i] & mask) != (b[i] & mask)) return false;
    remaining -= take;
  }
  return true;
}
