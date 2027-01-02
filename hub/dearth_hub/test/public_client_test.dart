import 'dart:async';
import 'dart:io';

import 'package:dearth_hub/src/public_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

/// URLs a device names reach only the public internet (from the 2026-10-11 review, fixed).
void main() {
  test('private, loopback and link-local addresses are not public', () {
    for (final a in ['127.0.0.1', '10.1.2.3', '172.16.0.1', '172.31.255.1', '192.168.1.10', '169.254.169.254', '100.64.0.1', '0.0.0.0', '::1', '::', 'fe80::1', 'fd00::1', '::ffff:192.168.1.1']) {
      expect(isPrivateAddress(InternetAddress(a)), isTrue, reason: a);
    }
    for (final a in ['93.184.216.34', '172.32.0.1', '8.8.8.8', '2606:4700::1111']) {
      expect(isPrivateAddress(InternetAddress(a)), isFalse, reason: a);
    }
  });

  test('SSRF: special-purpose IPv4/IPv6 ranges and IPv4-embedded prefixes are not public', () {
    for (final a in [
      '192.0.0.1',
      '192.0.0.255',
      '192.0.2.1',
      '192.88.99.1',
      '198.18.0.1',
      '198.19.255.254',
      '198.51.100.1',
      '203.0.113.1',
      '224.0.0.1',
      '239.255.255.255',
      '240.0.0.1',
      '255.255.255.255',
      '::ffff:10.0.0.1',
      '::ffff:192.168.1.1',
      '::ffff:127.0.0.1',
      '::ffff:192.0.2.1',
      '64:ff9b::7f00:1',
      '64:ff9b:1::1',
      '100::1',
      '2001::1',
      '2001:2::1',
      '2001:db8::1',
      '2002:7f00:1::1',
      '3fff::1',
      'fc00::1',
      'fd00::1',
      'fe80::1',
      'fec0::1',
      'ff02::1',
      '::192.168.1.1',
    ]) {
      expect(isPrivateAddress(InternetAddress(a)), isTrue, reason: a);
    }
    for (final a in [
      '192.169.0.1',
      '100.63.255.255',
      '100.128.0.1',
      '198.20.0.1',
      '223.255.255.255',
      '2001:4860:4860::8888',
      '2a00:1450:4001:81b::200e',
      '::ffff:8.8.8.8',
    ]) {
      expect(isPrivateAddress(InternetAddress(a)), isFalse, reason: a);
    }
  });

  test('refuses a LAN address, even behind a public redirect', () async {
    final seen = <Uri>[];
    final client = PublicOnlyClient(
      inner: MockClient((req) async {
        seen.add(req.url);
        if (req.url.path == '/hop') return http.Response('', 302, headers: {'location': 'http://192.168.1.1/admin'});
        return http.Response('ok', 200);
      }),
      lookup: (host) async => host == 'router.lan' ? [InternetAddress('192.168.1.1')] : [InternetAddress('93.184.216.34')],
    );
    expect((await client.get(Uri.parse('http://example.test/page'))).body, 'ok');
    await expectLater(client.get(Uri.parse('http://127.0.0.1:8080/api/health')), throwsA(isA<http.ClientException>()));
    await expectLater(client.get(Uri.parse('http://router.lan/')), throwsA(isA<http.ClientException>()));
    await expectLater(client.get(Uri.parse('http://example.test/hop')), throwsA(isA<http.ClientException>()));
    expect(seen.map((u) => u.toString()), ['http://example.test/page', 'http://example.test/hop'], reason: 'the LAN hop is never requested');
  });

  test('a request its caller gives up on is aborted at the far end too', () async {
    final abort = Completer<void>();
    http.BaseRequest? sent;
    final client = PublicOnlyClient(
      inner: MockClient.streaming((req, _) async {
        sent = req;
        return http.StreamedResponse(const Stream.empty(), 200);
      }),
      lookup: (_) async => [InternetAddress('93.184.216.34')],
    );
    await client.send(http.AbortableRequest('GET', Uri.parse('http://example.test/'), abortTrigger: abort.future));
    expect((sent! as http.Abortable).abortTrigger, same(abort.future));
  });

  test('a body past the cap stops', () async {
    final client = PublicOnlyClient(
      inner: MockClient((req) async => http.Response('x' * 2000, 200)),
      lookup: (_) async => [InternetAddress('93.184.216.34')],
      maxBytes: 1000,
    );
    await expectLater(client.get(Uri.parse('http://example.test/big')), throwsA(isA<http.ClientException>()));
  });
}
