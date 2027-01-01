import 'dart:convert';
import 'dart:io';

import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// How the Hub sends the web app (SPEC §12.10), read off the wire: the client
/// neither decompresses nor follows redirects.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late DearthHub hub;
  late Directory dir;
  late File js;
  final client = HttpClient()..autoUncompress = false;
  final script = 'console.log("the app");' * 200;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-web-app-test');
    final web = p.join(dir.path, 'web');
    await Directory(p.join(web, 'fonts/notocoloremoji/v39')).create(recursive: true);
    await File(p.join(web, 'index.html')).writeAsString('<html>the app</html>');
    await File(p.join(web, 'dearth_boot.js')).writeAsString('/* boot */');
    await File(p.join(web, 'sw.js')).writeAsString('/* sw */');
    await File(p.join(web, 'fonts/notocoloremoji/v39/emoji.0.woff2')).writeAsString('a font');
    js = File(p.join(web, 'main.dart.js'));
    await js.writeAsString(script);
    await File('${js.path}.br').writeAsString('as brotli');
    await File('${js.path}.gz').writeAsBytes(gzip.encode(utf8.encode(script)));
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, webDir: web, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, adminPassword: 'test-admin', autoApprove: true, jobsEnabled: false),
      inMemory: true,
    );
  });

  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });
  tearDownAll(() => client.close(force: true));

  Future<(HttpClientResponse, List<int>)> send(String path, {String accept = '', String method = 'GET', Map<String, String> headers = const {}}) async {
    final req = await client.openUrl(method, Uri.parse('http://127.0.0.1:${hub.port}$path'));
    req.followRedirects = false;
    req.headers.set('accept-encoding', accept);
    headers.forEach(req.headers.set);
    final res = await req.close();
    return (res, [await for (final chunk in res) ...chunk]);
  }

  test('SPEC §12.10: a file goes out as the smallest copy the browser takes', () async {
    final (br, brBody) = await send('/main.dart.js', accept: 'gzip, deflate, br, zstd');
    expect(br.headers.value('content-encoding'), 'br');
    expect(br.headers.value('content-type'), contains('javascript'));
    expect(br.headers.value('vary'), 'Accept-Encoding');
    expect(br.contentLength, brBody.length);
    expect(utf8.decode(brBody), 'as brotli');

    // What a browser offers on a plain http address.
    final (gz, gzBody) = await send('/main.dart.js', accept: 'gzip, deflate');
    expect(gz.headers.value('content-encoding'), 'gzip');
    expect(gz.contentLength, anyOf(-1, gzBody.length), reason: 'streamed gzip is chunked; a known length is also fine');
    expect(utf8.decode(gzip.decode(gzBody)), script);

    for (final accept in ['', 'identity', 'br;q=0, gzip;q=0.0']) {
      final (plain, body) = await send('/main.dart.js', accept: accept);
      expect(plain.headers.value('content-encoding'), isNull, reason: accept);
      expect(utf8.decode(body), script);
    }

    final (head, headBody) = await send('/main.dart.js', accept: 'gzip', method: 'HEAD');
    expect(head.headers.value('content-encoding'), 'gzip');
    expect(headBody, isEmpty);
    final (part, partBody) = await send('/main.dart.js', accept: 'gzip', headers: {'range': 'bytes=0-6'});
    expect((part.statusCode, part.headers.value('content-encoding'), utf8.decode(partBody)), (206, null, 'console'));
  });

  test('SPEC §12.10: copies an earlier build left behind are not served', () async {
    final old = DateTime.now().subtract(const Duration(hours: 1));
    await File('${js.path}.br').setLastModified(old);
    await File('${js.path}.gz').setLastModified(old);
    final (res, body) = await send('/main.dart.js', accept: 'gzip, br');
    expect(res.headers.value('content-encoding'), isNull);
    expect(utf8.decode(body), script);
  });

  test('SPEC §12.10: the browser asks for each file again, and an update shows at once', () async {
    final (first, _) = await send('/main.dart.js', accept: 'gzip');
    expect(first.headers.value('cache-control'), 'no-cache');
    final etag = first.headers.value('etag')!;
    final (same, sameBody) = await send('/main.dart.js', accept: 'gzip', headers: {'if-none-match': etag});
    expect((same.statusCode, sameBody.length), (304, 0));
    expect(same.headers.value('cache-control'), 'no-cache');

    await js.writeAsString('$script// new');
    await File('${js.path}.gz').writeAsBytes(gzip.encode(utf8.encode('$script// new')));
    final (updated, body) = await send('/main.dart.js', accept: 'gzip', headers: {'if-none-match': etag});
    expect(updated.statusCode, 200);
    expect(utf8.decode(gzip.decode(body)), endsWith('// new'));
  });

  test('SPEC §12.10: bundled fallback fonts come from the Hub, the others from Google', () async {
    final (own, body) = await send('/fonts/notocoloremoji/v39/emoji.0.woff2');
    expect((own.statusCode, utf8.decode(body)), (200, 'a font'));
    expect(own.headers.value('cache-control'), contains('immutable'));

    final (other, _) = await send('/fonts/notosanshebrew/v50/some-Font_1.woff2');
    expect(other.statusCode, 302);
    expect(other.headers.value('location'), 'https://fonts.gstatic.com/s/notosanshebrew/v50/some-Font_1.woff2');

    // Nothing else redirects: any other path is a page of the app.
    for (final path in ['/fonts/notosans/v1/page.html', '/fonts//evil.example/v1/x.woff2', '/calendar']) {
      final (page, html) = await send(path);
      expect((page.statusCode, utf8.decode(html)), (200, '<html>the app</html>'), reason: path);
    }
  });

  test('M1: API 404s stay JSON when the web app is configured, while SPA routes still get index.html', () async {
    Future<(HttpClientResponse, String)> request(String method, String path, {Object? body}) async {
      final req = await client.openUrl(method, Uri.parse('http://127.0.0.1:${hub.port}$path'));
      req.headers.set('accept-encoding', '');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final res = await req.close();
      return (res, await utf8.decodeStream(res));
    }

    final (claim, claimBody) = await request('POST', '/api/pair/claim', body: {'code': 'NOPE'});
    expect(claim.statusCode, 404);
    expect(jsonDecode(claimBody), containsPair('error', 'invalid_code'));

    final (missing, missingBody) = await request('GET', '/api/does-not-exist');
    expect(missing.statusCode, 404);
    expect(jsonDecode(missingBody), containsPair('error', 'not_found'));

    final (spa, spaBody) = await request('GET', '/some-spa-route');
    expect((spa.statusCode, spaBody), (200, '<html>the app</html>'));
  });

  test('SPEC §12.10: large JSON replies are compressed, small ones are not', () async {
    Future<Map<String, Object?>> pair(String step, Map<String, Object?> body) async {
      final req = await client.postUrl(Uri.parse('http://127.0.0.1:${hub.port}/api/pair/$step'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
      return jsonDecode(await utf8.decodeStream(await req.close())) as Map<String, Object?>;
    }

    final start = await pair('start', {'name': 'Phone', 'platform': 'test', 'role': 'personal'});
    final paired = await pair('status', {'pairingId': start['pairingId'], 'secret': start['secret']});
    final device = {'authorization': 'Bearer ${paired['token']}'};
    const path = '/api/recipes/search?q=chicken';
    final (plain, plainBody) = await send(path, headers: device);
    expect((plain.statusCode, plain.headers.value('content-encoding')), (200, null));
    expect(plainBody.length, greaterThan(1024));

    final (gz, gzBody) = await send(path, accept: 'gzip', headers: {...device, 'origin': 'http://localhost:1234'});
    expect(gz.headers.value('content-encoding'), 'gzip');
    expect(gz.contentLength, anyOf(-1, gzBody.length), reason: 'streamed gzip is chunked; a known length is also fine');
    expect(gz.headers.value('vary'), 'Accept-Encoding, Origin');
    expect(gzBody.length, lessThan(plainBody.length));
    expect(jsonDecode(utf8.decode(gzip.decode(gzBody))), isNotEmpty);

    final (health, _) = await send('/api/health', accept: 'gzip');
    expect(health.headers.value('content-encoding'), isNull);
  });

  test('OPS-11: security headers include a Flutter-compatible CSP and Permissions-Policy, without COOP/COEP', () async {
    final (res, _) = await send('/');
    final csp = res.headers.value('content-security-policy');
    expect(csp, isNotNull);
    expect(csp, contains("object-src 'none'"));
    expect(csp, contains("frame-ancestors 'self'"));
    expect(csp, contains('wasm-unsafe-eval'));
    expect(csp, contains('https://fonts.gstatic.com'));
    expect(csp, isNot(contains(r"'unsafe-eval'")));
    final scriptSrc = RegExp(r'script-src ([^;]*)').firstMatch(csp!)!.group(1)!;
    expect(scriptSrc, isNot(contains(r"'unsafe-inline'")), reason: 'boot scripts are same-origin files');
    expect(scriptSrc, isNot(contains(r"'unsafe-eval'")), reason: 'CSP stays strict (wasm-unsafe-eval only)');
    expect(csp, contains("worker-src 'self' blob:"));
    expect(res.headers.value('permissions-policy'), contains('camera=()'));
    expect(res.headers.value('cross-origin-opener-policy'), isNull);
    expect(res.headers.value('cross-origin-embedder-policy'), isNull);
  });

  test('OPS-11: missing boot and build assets are clean 404s, not SPA HTML', () async {
    // Remove the fixture's shell assets so missing main.dart.js / dearth_boot.js
    // / sw.js are exercised alongside the assets the fixture never had.
    for (final name in ['main.dart.js', 'dearth_boot.js', 'sw.js']) {
      await File(p.join(dir.path, 'web', name)).delete();
    }
    for (final path in [
      '/main.dart.js',
      '/dearth_boot.js',
      '/sw.js',
      '/flutter_bootstrap.js',
      '/flutter.js',
      '/main.dart.mjs',
      '/main.dart.wasm',
      '/main.dart_module1.wasm',
      '/manifest.json',
      '/favicon.png',
      '/sqlite3.wasm',
      '/drift_worker.js',
      '/canvaskit/canvaskit.js',
      '/canvaskit/skwasm.wasm',
      '/assets/FontManifest.json',
      '/assets/AssetManifest.bin',
      '/assets/NOTICES',
      '/icons/Icon-192.png',
      '/assets/images/missing.webp',
    ]) {
      final (res, body) = await send(path);
      expect(res.statusCode, 404, reason: path);
      expect(utf8.decode(body), isNot(contains('<html>the app</html>')), reason: path);
    }
    // Client-side routes still get the app shell.
    for (final path in ['/', '/calendar', '/settings/display', '/lists/abc', '/pair/AB12CD']) {
      final (page, html) = await send(path);
      expect((page.statusCode, utf8.decode(html)), (200, '<html>the app</html>'), reason: path);
    }
  });

  test('OPS-11: web shell uses the self-hosted boot script and the Hub serves it', () async {
    final (res, body) = await send('/dearth_boot.js');
    expect(res.statusCode, 200);
    expect(res.headers.value('content-type'), contains('javascript'));
    expect(utf8.decode(body), '/* boot */');

    // Missing shell assets are a clean 404, not the SPA HTML fallback.
    await File(p.join(dir.path, 'web', 'dearth_boot.js')).delete();
    final (missing, _) = await send('/dearth_boot.js');
    expect(missing.statusCode, 404);

    // The generated worker is served same-origin with no-cache, never as HTML.
    final (swRes, swBody) = await send('/sw.js');
    expect(swRes.statusCode, 200);
    expect(swRes.headers.value('content-type'), contains('javascript'));
    expect(swRes.headers.value('cache-control'), 'no-cache');
    expect(utf8.decode(swBody), '/* sw */');

    final index = _repoFile('apps/dearth_app/web/index.html').readAsStringSync();
    expect(index, contains('<script src="dearth_boot.js"></script>'));
    expect(index, isNot(contains('<script>')), reason: 'no inline boot scripts under script-src self');
    final boot = _repoFile('apps/dearth_app/web/dearth_boot.js').readAsStringSync();
    expect(boot, contains("serviceWorker.register('sw.js')"));
    expect(boot, contains("window.addEventListener('flutter-first-frame'"));
    expect(boot, contains('requestIdleCallback'));
    expect(boot, contains('setTimeout(registerServiceWorker'));
    expect(boot, contains('beforeinstallprompt'));
    expect(boot, contains('dearth-clear-caches'));
    // Registration must never happen on window.load alongside Flutter boot.
    expect(boot, isNot(contains("addEventListener('load'")));
    // The worker precaches the shell without forced reload fetches.
    final swTemplate = _repoFile('tool/web_sw.template.js').readAsStringSync();
    expect(swTemplate, contains('PRECACHE'));
    expect(swTemplate, isNot(contains("cache: 'reload'")));
    expect(swTemplate, contains('dearth-clear-caches'));
  });
}

File _repoFile(String relative) {
  var dir = Directory.current;
  while (!File(p.join(dir.path, 'apps/dearth_app/web/index.html')).existsSync()) {
    final parent = dir.parent;
    if (parent.path == dir.path) fail('repo root not found from ${Directory.current.path}');
    dir = parent;
  }
  return File(p.join(dir.path, relative));
}
