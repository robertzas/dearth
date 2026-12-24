import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf_static/shelf_static.dart';

import 'http_utils.dart';

/// Where Flutter's web engine finds the fonts it falls back to.
const _googleFonts = 'https://fonts.gstatic.com/s/';

/// Isolates the page from other sites' (SPEC §12.10), without which Chrome
/// withholds the shared memory that the renderer's own thread and SQLite's
/// file storage need. On every file, since a worker's script must carry them
/// too. `credentialless` and not `require-corp`, which blocks a picture element
/// from any site that doesn't opt in. Browsers heed both only over HTTPS or on
/// localhost, and Safari doesn't know `credentialless`: there the app runs
/// without, as it did before.
const _isolation = {
  'cross-origin-opener-policy': 'same-origin',
  'cross-origin-embedder-policy': 'credentialless',
};
final _fontPath = RegExp(r'^fonts/([a-z0-9]+/v\d+/[\w.-]+\.(?:woff2|ttf|otf))$');

/// Serves the web app in [dir] (SPEC §12.10), or null when there is none.
///
/// * A file goes out as the `.br` or `.gz` beside it (`tool/web_finish.mjs`
///   writes them) when the browser takes that: `main.dart.js` is 6 MB as it is
///   and 1.5 to 1.7 MB compressed.
/// * The browser keeps files but asks each time whether they are current (a
///   304 on their ETag), so an update shows on the next load. Fallback fonts
///   carry their version in the path and never change.
/// * Every file carries the headers that isolate the page ([_isolation]).
/// * A fallback font the build doesn't bundle (Chinese, Hebrew, …) redirects
///   to Google Fonts.
/// * Any other unknown path is a page of the app.
Handler? webAppHandler(String? dir) {
  if (dir == null || !Directory(dir).existsSync()) return null;
  final files = createStaticHandler(dir, defaultDocument: 'index.html');
  final index = File(p.join(dir, 'index.html'));
  return (Request req) async {
    final path = req.url.path;
    final res = await files(req);
    if (res.statusCode != 404 || path.startsWith('api/')) {
      final headers = {
        ..._isolation,
        'cache-control': _fontPath.hasMatch(path) ? 'public, max-age=31536000, immutable' : 'no-cache',
        'vary': 'Accept-Encoding',
      };
      final packed = res.statusCode == 200 ? await _compressed(req, dir) : null;
      if (packed == null) return res.change(headers: headers);
      final (file, encoding, length) = packed;
      return res.change(
        body: req.method == 'HEAD' ? null : file.openRead(),
        headers: {...headers, 'content-encoding': encoding, 'content-length': '$length', 'accept-ranges': null},
      );
    }
    final font = _fontPath.firstMatch(path);
    if (font != null) return Response.found('$_googleFonts${font[1]}', headers: {'cache-control': 'no-cache'});
    if (!index.existsSync()) return res;
    return Response.ok(index.openRead(), headers: {..._isolation, 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-cache'});
  };
}

/// The compressed copy of the file [req] names, the smallest the browser
/// takes: the file, its encoding and its length.
Future<(File, String, int)?> _compressed(Request req, String dir) async {
  final segments = req.url.pathSegments;
  if (segments.isEmpty || segments.last.isEmpty) return null;
  final path = p.joinAll([dir, ...segments]);
  final original = await FileStat.stat(path);
  for (final (encoding, suffix) in const [('br', '.br'), ('gzip', '.gz')]) {
    if (!acceptsEncoding(req, encoding)) continue;
    final stat = await FileStat.stat('$path$suffix');
    if (stat.type != FileSystemEntityType.file) continue;
    // Left over from an earlier build: `flutter build web` by hand replaces
    // the file, not the copies. Unpacking an archive writes both within
    // seconds, in any order.
    if (original.modified.difference(stat.modified) > const Duration(seconds: 10)) continue;
    return (File('$path$suffix'), encoding, stat.size);
  }
  return null;
}
