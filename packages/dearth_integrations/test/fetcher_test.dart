import 'dart:async';
import 'dart:convert';

import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

String _httpDate(DateTime utc) {
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${days[utc.weekday - 1]}, ${utc.day.toString().padLeft(2, '0')} ${months[utc.month - 1]} ${utc.year} '
      '${utc.hour.toString().padLeft(2, '0')}:${utc.minute.toString().padLeft(2, '0')}:${utc.second.toString().padLeft(2, '0')} GMT';
}

/// The HTTP layer every adapter shares (SPEC §13.1): what it retries, how
/// long it waits, and what it never repeats.
void main() {
  final waits = <Duration>[];
  Fetcher fetcher(Future<http.Response> Function(http.Request req) handler, {Duration timeout = const Duration(seconds: 20)}) {
    waits.clear();
    return Fetcher(client: MockClient(handler), timeout: timeout, sleep: (d) async => waits.add(d));
  }

  final url = Uri.parse('https://api.test/thing');

  test('a 5xx is retried twice with growing backoff, then reported', () async {
    var calls = 0;
    final f = fetcher((_) async {
      calls++;
      return http.Response('down', 502);
    });
    await expectLater(f.getJson('t', url), throwsA(isA<ProviderException>().having((e) => e.status, 'status', 502).having((e) => e.isRetryable, 'retryable', isTrue)));
    expect(calls, 3);
    expect(waits, hasLength(2));
    expect(waits[1], greaterThan(waits[0]));
  });

  test('a short Retry-After is honoured (seconds or HTTP-date); a long one fails fast with retryAfter', () async {
    var calls = 0;
    var f = fetcher((_) async => ++calls == 1 ? http.Response('', 429, headers: {'retry-after': '3'}) : http.Response('{"ok":true}', 200));
    expect(await f.getJson('t', url), {'ok': true});
    expect(waits, [const Duration(seconds: 3)]);

    calls = 0;
    final soon = DateTime.now().toUtc().add(const Duration(seconds: 5));
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    String httpDate(DateTime t) => '${days[t.weekday - 1]}, ${t.day.toString().padLeft(2, '0')} ${months[t.month - 1]} ${t.year} '
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')} GMT';
    f = fetcher((_) async => ++calls == 1 ? http.Response('', 429, headers: {'retry-after': httpDate(soon)}) : http.Response('{"ok":true}', 200));
    expect(await f.getJson('t', url), {'ok': true});
    // HTTP-date has one-second granularity and truncates sub-second time.
    expect(waits.last.inSeconds, inInclusiveRange(4, 5));

    calls = 0;
    f = fetcher((_) async => ++calls == 1 ? http.Response('', 429, headers: {'retry-after': '3600'}) : http.Response('{}', 200));
    await expectLater(
      f.getJson('t', url),
      throwsA(isA<ProviderException>().having((e) => e.retryAfter, 'retryAfter', const Duration(hours: 1)).having((e) => e.status, 'status', 429)),
    );
    expect(calls, 1, reason: 'an hour is not slept through or retried immediately');
    expect(waits, isEmpty);
  });

  test('HUB-7: 403 is forbidden/quota, not an expired sign-in', () async {
    final forbidden = ProviderException('google', 'forbidden', status: 403, body: 'insufficientPermissions');
    expect(forbidden.isAuth, isFalse);
    expect(forbidden.isForbidden, isTrue);
    expect(forbidden.isRateLimited, isFalse);
    final quota = ProviderException('google', 'forbidden', status: 403, body: '{"error":{"errors":[{"reason":"rateLimitExceeded"}]}}');
    expect(quota.isRateLimited, isTrue);
    expect(quota.isRetryable, isFalse, reason: 'a quota refusal is spent, not transient (L1)');
    expect(quota.isAuth, isFalse);
    expect(ProviderException('g', 'expired', status: 401).isAuth, isTrue);
    final points = ProviderException('spoonacular', 'HTTP 402', status: 402);
    expect(points.isQuota, isTrue);
    expect(points.isRateLimited, isTrue);
    expect(points.isRetryable, isFalse);
    expect(ProviderException('g', 'slow down', status: 429).isRetryable, isTrue);
  });

  test('L1: one 403 quota response is fetched exactly once even with retries enabled', () async {
    var calls = 0;
    final f = fetcher((_) async {
      calls++;
      return http.Response('{"error":{"errors":[{"reason":"rateLimitExceeded"}]}}', 403);
    });
    await expectLater(
      f.getJson('google', url),
      throwsA(isA<ProviderException>().having((e) => e.status, 'status', 403).having((e) => e.isRateLimited, 'rateLimited', isTrue).having((e) => e.isRetryable, 'retryable', isFalse)),
    );
    expect(calls, 1, reason: 'maxRetries is 2 here; a quota 403 must not retry');
    expect(waits, isEmpty);
  });

  test('HUB-14/SEC-12: responses beyond the byte cap are refused without buffering everything', () async {
    final f = Fetcher(
      client: MockClient.streaming((req, _) async => http.StreamedResponse(Stream.value(List.filled(100, 1)), 200)),
      maxResponseBytes: 50,
      sleep: (_) async {},
    );
    await expectLater(f.getJson('t', url), throwsA(isA<ProviderException>().having((e) => e.status, 'status', 413)));
  });

  test('HTTP errors name only the host, never a secret path or query', () async {
    final f = fetcher((_) async => http.Response('nope', 404));
    final secret = Uri.parse('https://api.test/secret-token-123/thing?key=sk_live_secret');
    ProviderException? caught;
    try {
      await f.getJson('t', secret);
    } on ProviderException catch (e) {
      caught = e;
    }
    expect(caught, isNotNull);
    expect(caught!.message, 'HTTP 404 from api.test');
    expect(caught.toString(), isNot(contains('secret-token-123')));
    expect(caught.toString(), isNot(contains('sk_live_secret')));
  });

  test('an oversized declared Content-Length is refused without waiting for the body', () async {
    var cancelled = false;
    final body = StreamController<List<int>>(onCancel: () {
      cancelled = true;
    });
    final f = Fetcher(
      client: MockClient.streaming((req, _) async => http.StreamedResponse(body.stream, 200, contentLength: 100)),
      maxResponseBytes: 50,
      sleep: (_) async {},
    );
    await expectLater(
      f.getJson('t', url).timeout(const Duration(seconds: 1)),
      throwsA(isA<ProviderException>().having((e) => e.status, 'status', 413)),
    );
    await Future<void>.delayed(Duration.zero);
    expect(cancelled, isTrue, reason: 'the unread body is cancelled, not drained');
    await body.close();
  });

  test('send maxBytes caps streaming bodies below maxResponseBytes and stops reading', () async {
    var cancelled = false;
    late final StreamController<List<int>> body;
    body = StreamController<List<int>>(
      onListen: () {
        body.add(List.filled(20, 65));
        body.add(List.filled(20, 65));
        body.add(List.filled(20, 65));
      },
      onCancel: () {
        cancelled = true;
      },
    );
    final f = Fetcher(
      client: MockClient.streaming((req, _) async => http.StreamedResponse(body.stream, 200)),
      maxResponseBytes: 1000,
      sleep: (_) async {},
    );
    await expectLater(
      f.send('t', 'GET', url, maxBytes: 39),
      throwsA(isA<ProviderException>().having((e) => e.status, 'status', 413)),
    );
    await Future<void>.delayed(Duration.zero);
    expect(cancelled, isTrue);
    await body.close();

    final ok = Fetcher(
      client: MockClient.streaming((req, _) async => http.StreamedResponse(Stream.value(List.filled(40, 65)), 200)),
      maxResponseBytes: 1000,
      sleep: (_) async {},
    );
    expect((await ok.send('t', 'GET', url, maxBytes: 40)).bodyBytes, hasLength(40));

    final capped = Fetcher(
      client: MockClient.streaming((req, _) async => http.StreamedResponse(Stream.value(List.filled(60, 1)), 200)),
      maxResponseBytes: 50,
      sleep: (_) async {},
    );
    await expectLater(
      capped.send('t', 'GET', url, maxBytes: 100),
      throwsA(isA<ProviderException>().having((e) => e.status, 'status', 413)),
    );
  });

  test('4xx other than 429 are not retried, and are classified', () async {
    var calls = 0;
    final f = fetcher((_) async {
      calls++;
      return http.Response('nope', 404);
    });
    await expectLater(f.getJson('t', url), throwsA(isA<ProviderException>().having((e) => e.isNotFound, 'notFound', isTrue)));
    expect(calls, 1);
  });

  test('a timeout is retried, then reported as one', () async {
    var calls = 0;
    final f = fetcher((_) {
      calls++;
      return Completer<http.Response>().future; // never answers
    }, timeout: const Duration(milliseconds: 10));
    await expectLater(f.getJson('t', url), throwsA(isA<ProviderException>().having((e) => e.message, 'message', contains('Timed out'))));
    expect(calls, 3);
  });

  test('a body that never ends times out like a missing answer, and its connection is let go', () async {
    Stream<List<int>> stalled() async* {
      yield utf8.encode('{"half":');
      await Completer<void>().future;
    }

    final sent = <http.BaseRequest>[];
    final f = Fetcher(
      client: MockClient.streaming((req, _) async {
        sent.add(req);
        return http.StreamedResponse(stalled(), 200);
      }),
      timeout: const Duration(milliseconds: 10),
      sleep: (_) async {},
    );
    await expectLater(f.getJson('t', url), throwsA(isA<ProviderException>().having((e) => e.message, 'message', contains('Timed out'))));
    expect(sent, hasLength(3), reason: 'retried like any timeout');
    for (final req in sent) {
      await (req as http.Abortable).abortTrigger!.timeout(const Duration(seconds: 1));
    }
  });

  test('one request can be given longer than the rest', () async {
    final f = fetcher((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return http.Response('photo', 200);
    }, timeout: const Duration(milliseconds: 5));
    expect((await f.send('t', 'GET', url, timeout: const Duration(seconds: 20))).body, 'photo');
    await expectLater(f.send('t', 'GET', url), throwsA(isA<ProviderException>()));
  });

  test('HUB-10: observed Date headers are tracked per provider and implausible skew is ignored', () async {
    final base = DateTime.now().toUtc();
    final googleDate = base.add(const Duration(hours: 1));
    final icsDate = base.subtract(const Duration(hours: 2));
    final f = Fetcher(
      client: MockClient((req) async {
        final date = switch (req.url.path) {
          '/tasks' => googleDate,
          '/feed' => icsDate,
          _ => base.add(const Duration(days: 30)), // malicious far-future server
        };
        return http.Response('{}', 200, headers: {'date': _httpDate(date)});
      }),
      maxRetries: 0,
      sleep: (_) async {},
    );
    await f.getJson('google-tasks', Uri.parse('https://tasks.test/tasks'));
    await f.getJson('ics', Uri.parse('https://ics.test/feed'));
    await f.getJson('bad', Uri.parse('https://bad.test/x'));
    final local = DateTime.now().millisecondsSinceEpoch;
    expect(f.nowMs('google-tasks'), closeTo(googleDate.millisecondsSinceEpoch, 5000), reason: 'ICS did not overwrite Google time');
    expect(f.nowMs('ics'), closeTo(icsDate.millisecondsSinceEpoch, 5000));
    expect(f.nowMs('bad'), closeTo(local, 5000), reason: 'a Date 30 days ahead is outside the accepted skew and ignored');
    expect(f.nowMs(), closeTo(local, 5000), reason: 'no-arg falls back to the local clock, never a poisoned provider clock');
    expect((f.nowMs('google-tasks') - f.nowMs('ics')) ~/ 60000, inInclusiveRange(178, 182));
  });

  test('HUB-7: POSTs are sent once by default; only an explicitly idempotent one retries', () async {
    var calls = 0;
    final f = fetcher((_) async {
      calls++;
      return http.Response('busy', 503);
    });
    await expectLater(f.postJson('t', url, body: <String, Object?>{'title': 'x'}), throwsA(isA<ProviderException>()));
    expect(calls, 1, reason: 'a timeout after the server applied a POST may duplicate it');
    calls = 0;
    await expectLater(f.postJson('t', url, body: <String, Object?>{'q': 'x'}, retry: true), throwsA(isA<ProviderException>()));
    expect(calls, 3, reason: 'explicitly idempotent posts still retry');
  });
}
