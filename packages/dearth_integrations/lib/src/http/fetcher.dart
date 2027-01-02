import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Error from a provider call, classified for retry/backoff decisions.
class ProviderException implements Exception {
  ProviderException(this.provider, this.message, {this.status, this.retryAfter, this.body});

  final String provider;
  final String message;
  final int? status;
  final Duration? retryAfter;
  final String? body;

  /// 401 means the credential is missing/expired: reconnect can fix it.
  bool get isAuth => status == 401;

  /// 403 is a permission/quota refusal: reconnecting usually cannot fix it.
  bool get isForbidden => status == 403 && !isRateLimited;

  bool get isNotFound => status == 404;

  /// Spoonacular reports daily points exhausted as HTTP 402, and Google reports
  /// some daily quotas as HTTP 403 with a quota body.
  bool get isQuota =>
      status == 402 ||
      (status == 403 && RegExp(r'quota|rate ?limit|dailyLimit|userRateLimit|rateLimitExceeded', caseSensitive: false).hasMatch('${body ?? ''} $message'));

  bool get isRateLimited => status == 429 || isQuota;

  /// Only transient rate limits (429), missing answers and 5xx retry. A 402 or
  /// quota 403 is spent for the day/period: retrying it just burns quota (L1).
  bool get isRetryable => status == null || status == 429 || status! >= 500;

  @override
  String toString() => 'ProviderException($provider${status == null ? '' : ' $status'}): $message';
}

/// Thin HTTP layer shared by every adapter (SPEC §13.1): timeouts, a
/// descriptive User-Agent, JSON decoding, bounded retries with jitter for
/// transient failures, and `Retry-After` support. Tests inject a
/// `MockClient`, so no adapter ever needs the network in CI.
class Fetcher {
  Fetcher({
    http.Client? client,
    this.userAgent = 'Dearth/0.1 (+https://github.com/robertzas/dearth)',
    this.timeout = const Duration(seconds: 20),
    this.maxRetries = 2,
    this.maxResponseBytes = 16 * 1024 * 1024,
    Future<void> Function(Duration)? sleep,
  })  : client = client ?? http.Client(),
        _sleep = sleep ?? Future<void>.delayed;

  final http.Client client;
  final String userAgent;

  /// How long one try may take, from connecting to the last byte of the body:
  /// a connection that stalls halfway through would otherwise never end.
  final Duration timeout;

  /// [send]'s `timeout` for what may be big or slow to arrive: images and
  /// calendar feeds.
  static const downloadTimeout = Duration(minutes: 1);

  final int maxRetries;

  /// Hard cap on any response body (HUB-14/SEC-12): a misbehaving provider
  /// must not be able to exhaust the Hub's memory.
  final int maxResponseBytes;
  final Future<void> Function(Duration) _sleep;
  final math.Random _random = math.Random();

  /// A `Date` header more than this far from the Hub's own clock is treated
  /// as bad server time rather than poisoning remote cursors (HUB-10). A
  /// normal Google server is within seconds; far-future headers used to
  /// tombstone calendar events and skip Google Tasks changes.
  static const maxClockSkew = Duration(hours: 24);

  /// Observed server clocks, by provider key: an ICS/recipe/weather host can
  /// never advance Google's cursor or another provider's full-sync window.
  final Map<String, ({int serverMs, int observedAtMs})> _clocks = {};

  /// [provider]'s clock as last seen in a `Date` header, advanced locally
  /// since. Falls back to this machine's clock when that provider sent no
  /// plausible Date (HUB-10: never trust local wall time for remote cursors).
  int nowMs([String? provider]) {
    final observed = provider == null ? null : _clocks[provider];
    if (observed == null) return DateTime.now().millisecondsSinceEpoch;
    return observed.serverMs + (DateTime.now().millisecondsSinceEpoch - observed.observedAtMs);
  }

  void _observeDate(String provider, String? date) {
    final parsed = date == null ? null : _parseHttpDate(date);
    if (parsed == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final serverMs = parsed.millisecondsSinceEpoch;
    if ((serverMs - now).abs() > maxClockSkew.inMilliseconds) return;
    _clocks[provider] = (serverMs: serverMs, observedAtMs: now);
  }

  Future<http.Response> send(
    String provider,
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
    bool retry = true,
    Duration? timeout,
    int? maxBytes,
  }) async {
    final limit = timeout ?? this.timeout;
    var attempt = 0;
    while (true) {
      attempt++;
      http.Response res;
      final abort = Completer<void>();
      try {
        final req = http.AbortableRequest(method, uri, abortTrigger: abort.future)
          ..headers.addAll({'User-Agent': userAgent, 'Accept': 'application/json', ...?headers});
        if (body is String) {
          req.body = body;
        } else if (body is List<int>) {
          req.bodyBytes = body;
        } else if (body is Map<String, String>) {
          req.bodyFields = body;
        } else if (body != null) {
          req.headers['Content-Type'] = 'application/json';
          req.body = jsonEncode(body);
        }
        res = await _exchange(provider, req, maxBytes: maxBytes).timeout(limit);
      } on TimeoutException {
        abort.complete(); // or the stalled connection stays open
        if (retry && attempt <= maxRetries) {
          await _sleep(_backoff(attempt));
          continue;
        }
        throw ProviderException(provider, 'Timed out after ${limit.inSeconds}s');
      } on http.ClientException catch (e) {
        // Public-address/URL policy failures are deterministic; retrying them
        // only wastes time and hides the error (HUB-15).
        final permanent = e.message.contains('Not a public address') || e.message.contains('Only http(s)') || e.message.contains('Response too large');
        if (!permanent && retry && attempt <= maxRetries) {
          await _sleep(_backoff(attempt));
          continue;
        }
        throw ProviderException(provider, 'Network error: ${e.message}');
      }
      _observeDate(provider, res.headers['date']);
      if (res.statusCode >= 200 && res.statusCode < 300) return res;
      final retryAfter = _retryAfter(res.headers['retry-after']);
      final ex = ProviderException(
        provider,
        'HTTP ${res.statusCode} from ${uri.host}',
        status: res.statusCode,
        retryAfter: retryAfter,
        body: res.body.length > 500 ? res.body.substring(0, 500) : res.body,
      );
      // A long Retry-After means "come back much later": fail fast with the
      // retryAfter attached so jobs/UI schedule it, instead of hammering.
      if (retryAfter != null && retryAfter >= const Duration(seconds: 30)) throw ex;
      if (retry && ex.isRetryable && attempt <= maxRetries) {
        await _sleep(retryAfter ?? _backoff(attempt));
        continue;
      }
      throw ex;
    }
  }

  Future<http.Response> _exchange(String provider, http.Request req, {int? maxBytes}) async {
    final limit = maxBytes != null && maxBytes < maxResponseBytes ? maxBytes : maxResponseBytes;
    final streamed = await client.send(req);
    final declared = streamed.contentLength;
    if (declared != null && declared > limit) {
      // Drop the stream instead of draining a body we already refuse.
      unawaited(streamed.stream.listen(null, onError: (Object _) {}).cancel().catchError((Object _) {}));
      throw ProviderException(provider, 'Response too large', status: 413);
    }
    final bytes = BytesBuilder(copy: false);
    final done = Completer<List<int>>();
    StreamSubscription<List<int>>? sub;
    void stop() {
      unawaited((sub?.cancel() ?? Future<void>.value()).catchError((Object _) {}));
    }

    sub = streamed.stream.listen(
      (chunk) {
        if (done.isCompleted) return;
        if (bytes.length + chunk.length > limit) {
          stop();
          done.completeError(ProviderException(provider, 'Response too large', status: 413));
          return;
        }
        bytes.add(chunk);
      },
      onError: (Object error, StackTrace stack) {
        if (!done.isCompleted) done.completeError(error, stack);
      },
      onDone: () {
        if (!done.isCompleted) done.complete(bytes.takeBytes());
      },
      cancelOnError: true,
    );
    if (done.isCompleted) stop();
    final bodyBytes = await done.future;
    return http.Response.bytes(
      bodyBytes,
      streamed.statusCode,
      request: req,
      headers: streamed.headers,
      isRedirect: streamed.isRedirect,
      persistentConnection: streamed.persistentConnection,
      reasonPhrase: streamed.reasonPhrase,
    );
  }

  Future<Object?> getJson(String provider, Uri uri, {Map<String, String>? headers}) async =>
      _decode(provider, await send(provider, 'GET', uri, headers: headers));

  /// POSTs [body]: a `Map<String, String>` goes as a form (OAuth token
  /// endpoints), any other map as JSON, so type JSON literals whose values
  /// are all strings as `<String, Object?>{…}`. Retries are off by default:
  /// a timeout after the server applied a POST may duplicate it (HUB-7);
  /// pass `retry: true` only for an explicitly idempotent endpoint.
  Future<Object?> postJson(String provider, Uri uri, {Map<String, String>? headers, Object? body, bool retry = false}) async =>
      _decode(provider, await send(provider, 'POST', uri, headers: headers, body: body, retry: retry));

  Future<String> getText(String provider, Uri uri, {Map<String, String>? headers}) async =>
      (await send(provider, 'GET', uri, headers: {'Accept': '*/*', ...?headers})).body;

  /// Decodes a response body as JSON (public for adapters that need headers).
  Object? decodeResponse(String provider, http.Response res) => _decode(provider, res);

  Object? _decode(String provider, http.Response res) {
    if (res.body.isEmpty) return null;
    try {
      return jsonDecode(res.body);
    } on FormatException {
      throw ProviderException(provider, 'Invalid JSON from ${res.request?.url.host}', status: res.statusCode);
    }
  }

  Duration _backoff(int attempt) {
    final base = 400 * math.pow(2, attempt - 1);
    return Duration(milliseconds: base.toInt() + _random.nextInt(250));
  }

  static Duration? _retryAfter(String? header) {
    if (header == null) return null;
    final text = header.trim();
    final secs = int.tryParse(text);
    if (secs != null) return Duration(seconds: secs < 0 ? 0 : secs);
    final at = _parseHttpDate(text);
    if (at == null) return null;
    final wait = at.difference(DateTime.now());
    return wait.isNegative ? Duration.zero : wait;
  }

  /// RFC 7231 IMF-fixdate, e.g. "Wed, 21 Oct 2015 07:28:00 GMT".
  static DateTime? _parseHttpDate(String text) {
    final m = RegExp(r'^[A-Za-z]{3}, (\d{1,2}) ([A-Za-z]{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$').firstMatch(text.trim());
    if (m == null) return null;
    const months = {'Jan': 1, 'Feb': 2, 'Mar': 3, 'Apr': 4, 'May': 5, 'Jun': 6, 'Jul': 7, 'Aug': 8, 'Sep': 9, 'Oct': 10, 'Nov': 11, 'Dec': 12};
    final month = months[m[2]];
    if (month == null) return null;
    return DateTime.utc(int.parse(m[3]!), month, int.parse(m[1]!), int.parse(m[4]!), int.parse(m[5]!), int.parse(m[6]!));
  }

  void close() => client.close();
}

/// Reads a map that must be a JSON object.
Map<String, Object?> asObject(Object? v, String provider) {
  if (v is Map<String, Object?>) return v;
  throw ProviderException(provider, 'Expected a JSON object');
}

List<Object?> asArray(Object? v) => v is List ? v : const [];
