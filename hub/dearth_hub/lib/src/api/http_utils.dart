import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';

import '../auth.dart';
import '../kernel.dart';
import '../rate_limit.dart';

final _log = Logger('http');

/// An error with an HTTP status and a stable machine-readable code.
class HttpError implements Exception {
  HttpError(this.status, this.code, [this.message]);
  final int status;
  final String code;
  final String? message;
  @override
  String toString() => 'HttpError($status $code${message == null ? '' : ': $message'})';
}

const _jsonHeaders = {'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store'};

Response jsonOk(Object? body, {int status = 200}) => Response(status, body: jsonEncode(body), headers: _jsonHeaders);

Response jsonError(int status, String code, [String? message]) => Response(status, body: jsonEncode({'error': code, 'message': ?message}), headers: _jsonHeaders);

/// The request body, refused past [maxBytes]. Collected as bytes: a growable
/// `List<int>` holds each byte in a machine word, eight times the body.
Future<Uint8List> readBody(Request r, {required int maxBytes}) async {
  final declared = r.contentLength;
  if (declared != null && declared > maxBytes) throw HttpError(413, 'too_large');
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in r.read()) {
    bytes.add(chunk);
    if (bytes.length > maxBytes) throw HttpError(413, 'too_large');
  }
  return bytes.takeBytes();
}

Future<Map<String, Object?>> readJson(Request r, {int maxBytes = 1 << 20}) async {
  final bytes = await readBody(r, maxBytes: maxBytes);
  if (bytes.isEmpty) return const {};
  try {
    // Large imports (household moves) decode off the Hub's event loop (HUB-14).
    final Object? v = bytes.length > 1 << 20 ? await Isolate.run(() => jsonDecode(utf8.decode(bytes))) : jsonDecode(utf8.decode(bytes));
    if (v is Map<String, Object?>) return v;
  } on FormatException {
    // fall through
  }
  throw HttpError(400, 'bad_json');
}

/// Whether a `?t=` token may be used on this route (SEC-9/OPS-10): image and
/// blob GETs rendered by widgets that cannot set headers. Every other route
/// must use `Authorization: Bearer`.
bool queryTokenAllowed(Request r) {
  if (r.method != 'GET') return false;
  final p = r.url.path;
  return p.startsWith('api/blobs/') || p == 'api/img' || p.startsWith('api/ha/camera/');
}

String? bearerToken(Request r) {
  final h = r.headers['authorization'];
  if (h != null && h.toLowerCase().startsWith('bearer ')) return h.substring(7).trim();
  return queryTokenAllowed(r) ? r.url.queryParameters['t'] : null;
}

/// A paired device whose role is allowed on this endpoint.
Future<DeviceIdentity> requireDeviceRole(Request r, HubAuth auth, Set<String> roles, {String? message}) async {
  final id = await requireDevice(r, auth);
  if (!roles.contains(id.role)) throw HttpError(403, 'forbidden', message ?? 'This needs a grown-up display');
  return id;
}

/// Resolves the calling device or throws 401. The message says what to do
/// (SPEC §9.2): with no token the caller never paired; with one the Hub
/// doesn't know, it was removed or the Hub lost its data, and it has to pair
/// again. Apps show it as is, so it never just says "pair first" to a device
/// that thinks it is paired.
Future<DeviceIdentity> requireDevice(Request r, HubAuth auth) async {
  final token = bearerToken(r);
  final id = await auth.deviceForToken(token);
  if (id != null) return id;
  if (token == null || token.isEmpty) throw HttpError(401, 'unauthorized', 'Pair this device with the Hub first');
  throw HttpError(401, 'unauthorized', "This device isn't paired with the Hub anymore. Pair it again from its start screen.");
}

/// Checks the admin password header, if any: true when it's right, an
/// error when it's wrong (counted per caller), false when there is none.
Future<bool> _adminPassword(Request r, HubAuth auth) async {
  final pw = r.headers['x-dearth-admin'];
  if (pw == null || pw.isEmpty) return false;
  final who = requestCallerKey(r);
  if (auth.adminFailures.blocked(who)) throw HttpError(429, 'too_many_attempts', 'Too many wrong passwords; try again in a few minutes');
  // Global backstop: delay non-local attempts once a distributed burst
  // exceeds it, never hard-block (the household's scripts and loopback admin
  // stay available; the local owner can also clear via the admin reset route).
  if (who != null) await auth.globalAdminFailures.waitBackoff('*');
  if (auth.adminFailures.blocked(who)) throw HttpError(429, 'too_many_attempts', 'Too many wrong passwords; try again in a few minutes');
  // Reserve the attempt before stretching: concurrent guesses cannot all pass
  // the check above and spawn PBKDF2 work. Only failures consume the budget;
  // each reservation refunds only its own success token (SEC-10).
  final callerAttempt = auth.adminFailures.reserve(who);
  final globalAttempt = who == null ? null : auth.globalAdminFailures.reserve('*');
  var ok = false;
  try {
    ok = await auth.checkAdminPassword(pw);
  } on AdminPasswordBusy {
    // This guess never ran PBKDF2: refund only its own reservations so an
    // overloaded Hub does not burn a caller's wrong-password budget.
    callerAttempt.refund();
    globalAttempt?.refund();
    throw HttpError(503, 'busy', 'The Hub is busy checking passwords; try again shortly');
  } finally {
    if (ok) {
      callerAttempt.refund();
      globalAttempt?.refund();
    }
  }
  if (ok) return true;
  throw HttpError(403, 'forbidden', 'Wrong admin password');
}

/// A paired device, or the admin password (scripts, household moves).
Future<void> requireReader(Request r, HubAuth auth) async {
  if (await _adminPassword(r, auth)) return;
  await requireDevice(r, auth);
}

/// Admin = an admin device token, or the admin password (scripts, first run).
Future<DeviceIdentity> requireAdmin(Request r, HubAuth auth) async {
  if (await _adminPassword(r, auth)) return DeviceIdentity.hub;
  // Neither credential (an empty password field, say): ask for one.
  final token = bearerToken(r);
  if (token == null || token.isEmpty) throw HttpError(401, 'unauthorized', "Enter the Hub's admin password, or use an admin device");
  final id = await requireDevice(r, auth);
  if (!id.admin) throw HttpError(403, 'forbidden', 'This device is not an admin device');
  return id;
}

Middleware errorMiddleware() =>
    (inner) => (request) async {
      try {
        return await inner(request);
      } on HijackException {
        rethrow; // WebSocket upgrades hijack the connection
      } on HttpError catch (e) {
        return jsonError(e.status, e.code, e.message);
      } on ProviderException catch (e) {
        _log.info('${request.method} /${request.url.path}: $e');
        return jsonError(e.isAuth ? 424 : 502, 'provider_error', e.message);
      } on FormatException catch (e) {
        return jsonError(400, 'bad_request', e.message);
      } on TypeError {
        return jsonError(400, 'bad_body', 'A field has the wrong type');
      } on ArgumentError catch (e) {
        return jsonError(400, 'bad_request', e.message == null ? null : '${e.message}');
      } on StateError catch (e) {
        return jsonError(409, 'conflict', e.message);
      } on Object catch (e, st) {
        _log.severe('Unhandled error on ${request.method} /${request.url.path}', e, st);
        return jsonError(500, 'internal', 'Something went wrong');
      }
    };

/// Same-origin by default; allows configured origins and local dev servers.
Middleware corsMiddleware(Set<String> allowed) =>
    (inner) => (request) async {
      final origin = request.headers['origin'];
      final ok = origin != null && (allowed.contains(origin) || RegExp(r'^https?://(localhost|127\.0\.0\.1)(:\d+)?$').hasMatch(origin));
      Map<String, String> headers() => {
        if (ok) 'access-control-allow-origin': origin,
        if (ok) 'access-control-allow-headers': 'authorization, content-type, x-dearth-admin',
        if (ok) 'access-control-allow-methods': 'GET, POST, PUT, DELETE, OPTIONS',
        if (ok) 'access-control-max-age': '600',
      };
      if (request.method == 'OPTIONS') return Response(ok ? 204 : 403, headers: headers());
      final res = await inner(request);
      return res.change(
        headers: {
          ...headers(),
          if (ok) 'vary': [?res.headers['vary'], 'Origin'].join(', '),
        },
      );
    };

/// Whether the caller takes [coding] (`gzip`, `br`). Browsers offer Brotli only
/// over HTTPS and on localhost, so a LAN address gets gzip.
bool acceptsEncoding(Request r, String coding) => (r.headers['accept-encoding'] ?? '').split(',').any((e) {
  final parts = e.toLowerCase().split(';').map((p) => p.trim()).toList();
  return parts.first == coding && !parts.skip(1).any(RegExp(r'^q=0(\.0*)?$').hasMatch);
});

/// Gzips JSON replies of a kilobyte and up (recipes, lists of devices).
/// `HttpServer.autoCompress` doesn't: it leaves every reply with a length
/// alone, and one made from a string has a length.
Middleware compressJson() =>
    (inner) => (request) async {
      final res = await inner(request);
      if (res.mimeType != 'application/json' || (res.contentLength ?? 0) < 1024) return res;
      if (res.headers.containsKey('content-encoding') || !acceptsEncoding(request, 'gzip')) return res;
      // Streamed gzip instead of buffering the whole JSON reply and its
      // compressed copy in memory (HUB-14).
      final headers = {...res.headers, 'content-encoding': 'gzip', 'vary': 'Accept-Encoding'}..remove('content-length');
      return Response(res.statusCode, body: gzip.encoder.bind(res.read()), headers: headers);
    };

Middleware securityHeaders({bool hsts = false}) =>
    (inner) => (request) async {
      final res = await inner(request);
      // A route may set a stricter policy of its own (blob downloads use a
      // sandbox CSP); never overwrite it with the page policy.
      final csp = res.headers['content-security-policy'] ??
          "default-src 'self'; script-src 'self' 'wasm-unsafe-eval' blob:; "
              "style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https: http:; font-src 'self' data: https://fonts.gstatic.com; "
              "connect-src 'self' ws: wss: https: http:; worker-src 'self' blob:; child-src 'self' blob:; "
              "object-src 'none'; base-uri 'self'; frame-ancestors 'self'; form-action 'self'";
      return res.change(headers: {
        'x-content-type-options': 'nosniff',
        'referrer-policy': 'same-origin',
        'x-frame-options': 'SAMEORIGIN',
        // Flutter-web compatible CSP (OPS-11); COOP/COEP stay OFF (OPFS perf,
        // ROADMAP "Decided against"). wasm-unsafe-eval is required by skwasm.
        // Boot hooks live in the same-origin dearth_boot.js so script-src
        // stays 'self' without unsafe-inline; fallback fonts redirect to
        // fonts.gstatic.com (web_app.dart), so font-src allows that origin.
        'content-security-policy': csp,
        'permissions-policy': 'camera=(), microphone=(), geolocation=(), payment=(), usb=()',
        if (hsts) 'strict-transport-security': 'max-age=31536000; includeSubDomains',
      });
    };

Middleware requestLog() =>
    (inner) => (request) async {
      final sw = Stopwatch()..start();
      final res = await inner(request);
      if (!request.url.path.startsWith('api/blobs') || res.statusCode >= 400) {
        _log.fine('${request.method} /${request.url.path} → ${res.statusCode} (${sw.elapsedMilliseconds} ms)');
      }
      return res;
    };

/// Small HTML page for OAuth completions.
Response htmlPage(String title, String message, {bool ok = true}) => Response.ok(
  '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
  '<title>$title</title><style>body{font-family:system-ui,sans-serif;background:#F7F4EE;color:#1E1C24;display:grid;place-items:center;height:100vh;margin:0}'
  'main{background:#fff;padding:40px 48px;border-radius:28px;box-shadow:0 8px 24px rgba(30,28,36,.12);max-width:420px;text-align:center}'
  'h1{font-size:28px;margin:0 0 12px}p{color:#5E5A66;line-height:1.5}</style></head>'
  '<body><main><div style="font-size:56px">${ok ? '✅' : '⚠️'}</div><h1>${const HtmlEscape().convert(title)}</h1>'
  '<p>${const HtmlEscape().convert(message)}</p></main></body></html>',
  headers: {'content-type': 'text/html; charset=utf-8'},
);

/// The query of an OAuth redirect address pasted back by hand (SPEC §13.2
/// paste-back flow). Forgiving, because people copy it off a phone: spaces
/// and line breaks, a missing scheme, or only the part from `code=` on.
Map<String, String> pastedRedirect(String text) {
  final s = text.replaceAll(RegExp(r'\s+'), '');
  final out = <String, String>{};
  for (final m in RegExp(r'(?:^|[?&#])(code|state|error)=([^&#]*)').allMatches(s)) {
    try {
      out[m[1]!] ??= Uri.decodeQueryComponent(m[2]!);
    } on ArgumentError {
      out[m[1]!] ??= m[2]!;
    }
  }
  return out;
}
