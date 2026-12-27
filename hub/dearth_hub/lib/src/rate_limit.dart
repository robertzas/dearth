import 'dart:io';

import 'package:shelf/shelf.dart';

/// Attempts per caller in a sliding window, for the unauthenticated edges
/// (pairing, the admin password). The 8-character pairing code and PBKDF2
/// make guessing slow already; this makes it hopeless, and keeps one caller
/// from filling the pairings table.
class RateLimiter {
  RateLimiter(this.max, this.window, {int Function()? now}) : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  final int max;
  final Duration window;
  final int Function() _now;
  final Map<String, List<int>> _hits = {};

  List<int> _recent(String key) {
    final cutoff = _now() - window.inMilliseconds;
    final list = _hits[key];
    if (list == null) return const [];
    list.removeWhere((t) => t <= cutoff);
    if (list.isEmpty) _hits.remove(key);
    return list;
  }

  /// Whether [key] has used up its attempts. A null key (this machine) is
  /// never limited: local scripts and the Hub built into the app.
  bool blocked(String? key) => key != null && _recent(key).length >= max;

  void hit(String? key) {
    if (key == null) return;
    _recent(key);
    (_hits[key] ??= []).add(_now());
    // Forget idle callers so the map can't grow without end.
    if (_hits.length > 10000) _hits.removeWhere((k, _) => _recent(k).isEmpty);
  }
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
  final peer = info.remoteAddress.address;
  final forwarded = _trustedForwarded(r, peer, trustedProxies);
  if (forwarded != null) return forwarded;
  return info.remoteAddress.isLoopback ? null : peer;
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

String? _trustedForwarded(Request r, String peer, List<String> trustedProxies) {
  if (trustedProxies.isEmpty) return null;
  final trusted = trustedProxies.any((cidr) => _matchesCidr(peer, cidr));
  if (!trusted) return null;
  final xff = r.headers['x-forwarded-for'];
  if (xff != null) {
    for (final part in xff.split(',')) {
      final ip = part.trim();
      if (ip.isNotEmpty && InternetAddress.tryParse(ip) != null) return ip;
    }
  }
  final fwd = r.headers['forwarded'];
  if (fwd != null) {
    for (final m in RegExp(r'for=\"?\[?([0-9a-fA-F:.]+)\]?\"?(?::\d+)?', caseSensitive: false).allMatches(fwd)) {
      final ip = m[1]!;
      if (InternetAddress.tryParse(ip) != null) return ip;
    }
  }
  return null;
}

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
