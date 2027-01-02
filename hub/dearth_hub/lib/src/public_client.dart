import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// The HTTP client for URLs a device hands the Hub (the image proxy, recipe
/// import). Any paired device can name one, kid-room displays included, so
/// it only reaches the public internet: an address on the Hub's own network
/// (the router's admin page, Home Assistant, the Hub itself) is refused,
/// redirects are followed here and checked hop by hop, and a body stops at
/// [maxBytes] instead of filling memory. Integrations the family configured
/// (Immich on the LAN, Home Assistant) keep the ordinary client.
class PublicOnlyClient extends http.BaseClient {
  PublicOnlyClient({http.Client? inner, this.maxBytes = 16 << 20, this.maxRedirects = 5, Future<List<InternetAddress>> Function(String host)? lookup})
      : _inner = inner,
        _lookup = lookup ?? InternetAddress.lookup,
        _http = inner == null ? HttpClient() : null {
    final client = _http;
    if (client != null) {
      client.findProxy = (_) => 'DIRECT';
      // Resolve and validate once, then connect to that pinned address: the
      // HTTP client cannot re-resolve to a LAN address between check and
      // connect (DNS rebinding, HUB-15). HTTPS still validates the original
      // hostname because HttpClient performs the TLS handshake for the URL.
      client.connectionFactory = (uri, proxyHost, proxyPort) => _connectPinned(uri);
    }
  }

  final http.Client? _inner;
  final HttpClient? _http;
  IOClient? _io;
  final int maxBytes;
  final int maxRedirects;
  final Future<List<InternetAddress>> Function(String host) _lookup;

  http.Client get _client => _inner ?? (_io ??= IOClient(_http!));

  Future<ConnectionTask<Socket>> _connectPinned(Uri url) async {
    final address = await _publicAddress(url);
    return Socket.startConnect(address, url.hasPort ? url.port : (url.isScheme('https') ? 443 : 80));
  }

  Future<InternetAddress> _publicAddress(Uri url) async {
    if (!url.isScheme('https') && !url.isScheme('http')) throw http.ClientException('Only http(s) URLs', url);
    final literal = InternetAddress.tryParse(url.host);
    final addresses = literal != null ? [literal] : await _lookup(url.host);
    if (addresses.isEmpty || addresses.any(isPrivateAddress)) throw http.ClientException('Not a public address', url);
    return addresses.first;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    var url = request.url;
    for (var hop = 0;; hop++) {
      await _checkPublic(url);
      final req = http.AbortableRequest(request.method, url, abortTrigger: request is http.Abortable ? request.abortTrigger : null)
        ..headers.addAll(request.headers)
        ..followRedirects = false;
      if (hop == 0 && request is http.Request && request.bodyBytes.isNotEmpty) req.bodyBytes = request.bodyBytes;
      final res = await _client.send(req);
      final location = res.headers['location'];
      if (res.statusCode >= 300 && res.statusCode < 400 && location != null) {
        await res.stream.drain<void>();
        if (hop >= maxRedirects) throw http.ClientException('Too many redirects', url);
        url = url.resolve(location);
        continue;
      }
      final declared = res.contentLength;
      if (declared != null && declared > maxBytes) {
        unawaited(res.stream.drain<void>().catchError((Object _) {}));
        throw http.ClientException('Response too large', url);
      }
      return http.StreamedResponse(
        _capped(res.stream, url),
        res.statusCode,
        contentLength: declared,
        request: res.request,
        headers: res.headers,
        isRedirect: res.isRedirect,
        persistentConnection: res.persistentConnection,
        reasonPhrase: res.reasonPhrase,
      );
    }
  }

  Stream<List<int>> _capped(Stream<List<int>> body, Uri url) async* {
    var total = 0;
    await for (final chunk in body) {
      total += chunk.length;
      if (total > maxBytes) throw http.ClientException('Response too large', url);
      yield chunk;
    }
  }

  Future<void> _checkPublic(Uri url) => _publicAddress(url);

  @override
  void close() {
    _inner?.close();
    _io?.close();
    _http?.close();
  }
}

/// Loopback, private, link-local, carrier-grade NAT and every other
/// non-globally-routable unicast address: everything that isn't the public
/// internet (SSRF guard for Hub-fetched URLs a paired device names). IPv4
/// special-purpose ranges and IPv6's global-unicast prefix are checked in full;
/// IPv4-mapped IPv6 is validated as the IPv4 address it carries.
bool isPrivateAddress(InternetAddress a) {
  final bytes = a.rawAddress;
  if (bytes.length == 4) return _isPrivateV4(bytes);
  if (bytes.length == 16) {
    // IPv4-mapped IPv6 (::ffff:10.0.0.1) is checked as the IPv4 it carries.
    if (bytes.sublist(0, 10).every((b) => b == 0) && bytes[10] == 0xff && bytes[11] == 0xff) {
      return _isPrivateV4(bytes.sublist(12));
    }
    // Only global unicast 2000::/3 can be a public destination. This rejects
    // ::/128, ::1, IPv4-compatible ::/96, NAT64 64:ff9b::/96 and 64:ff9b:1::/48,
    // discard 100::/64, ULA fc00::/7, link-local/site-local fe80::/10 fec0::/10,
    // multicast ff00::/8 and anything outside the global-unicast prefix.
    if ((bytes[0] & 0xe0) != 0x20) return true;
    // Special-purpose ranges allocated inside 2000::/3:
    // 2001::/23 covers Teredo (2001::/32), benchmarking (2001:2::/48),
    // ORCHID/ORCHIDv2 and other IETF protocol assignments.
    if (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] <= 0x01) return true;
    // 2001:db8::/32 documentation.
    if (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8) return true;
    // 2002::/16 6to4 (embeds an IPv4 address, can tunnel to private networks).
    if (bytes[0] == 0x20 && bytes[1] == 0x02) return true;
    // 3fff::/20 documentation.
    if (bytes[0] == 0x3f && bytes[1] == 0xff && (bytes[2] & 0xf0) == 0) return true;
    return false;
  }
  return true;
}

bool _isPrivateV4(List<int> bytes) {
  final (b0, b1, b2) = (bytes[0], bytes[1], bytes[2]);
  return b0 == 0 || // 0.0.0.0/8 "this network"
      b0 == 10 || // 10.0.0.0/8 private
      b0 == 127 || // 127.0.0.0/8 loopback
      (b0 == 100 && (b1 & 0xc0) == 64) || // 100.64.0.0/10 CGNAT
      (b0 == 169 && b1 == 254) || // 169.254.0.0/16 link-local
      (b0 == 172 && (b1 & 0xf0) == 16) || // 172.16.0.0/12 private
      (b0 == 192 && b1 == 0 && b2 == 0) || // 192.0.0.0/24 IETF protocol assignments
      (b0 == 192 && b1 == 0 && b2 == 2) || // 192.0.2.0/24 TEST-NET-1
      (b0 == 192 && b1 == 88 && b2 == 99) || // 192.88.99.0/24 6to4 relay anycast
      (b0 == 192 && b1 == 168) || // 192.168.0.0/16 private
      (b0 == 198 && (b1 == 18 || b1 == 19)) || // 198.18.0.0/15 benchmarking
      (b0 == 198 && b1 == 51 && b2 == 100) || // 198.51.100.0/24 TEST-NET-2
      (b0 == 203 && b1 == 0 && b2 == 113) || // 203.0.113.0/24 TEST-NET-3
      b0 >= 224; // 224.0.0.0/4 multicast and 240.0.0.0/4 reserved/broadcast
}
