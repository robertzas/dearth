import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart' show BooleanExpressionOperators, ComparableExpr, Value;
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

final _log = Logger('blobs');

/// Runs a command-line tool to its end, as [Process.run] does.
typedef RunTool = Future<ProcessResult> Function(String executable, List<String> arguments);

/// Content-addressed blob store + libvips derivative pipeline (SPEC §14.4).
class BlobStore {
  BlobStore(this.db, this.dir, {bool useVips = true, this._run = Process.run, Duration slowDownload = const Duration(seconds: 5), DateTime Function()? clock})
      : _clock = clock ?? DateTime.now,
        _vips = useVips ? null : Future.value(false),
        _downloads = _Queue(4, patience: slowDownload) {
    final variants = Directory(p.join(dir, 'v'))..createSync(recursive: true);
    // Left by a Hub that stopped while one was being made.
    for (final f in variants.listSync().whereType<File>()) {
      if (p.basename(f.path).contains(_partMark)) f.deleteSync();
    }
  }

  final DearthDb db;
  final String dir;
  final RunTool _run;
  final DateTime Function() _clock;
  Future<bool>? _vips;

  /// Forty recipe cards ask for forty pictures at once (SPEC §14.4).
  final _Queue _downloads;
  final _Queue _tools = _Queue(4);

  Future<ProcessResult> _tool(String executable, List<String> args) => _tools.run(() => _run(executable, args));

  /// In the name of a variant still being made. Before the extension, because
  /// vips picks the format from that.
  static const _partMark = '.part.';
  final Map<String, Future<File?>> _inflight = {};

  static const maxUploadBytes = 50 * 1024 * 1024;

  Future<bool> get vipsAvailable => _vips ??= _probeVips();

  Future<bool> _probeVips() async {
    try {
      final r = await _run('vips', ['--version']);
      return r.exitCode == 0;
    } on ProcessException {
      _log.warning('libvips (vips) not found — photos are served without resizing');
      return false;
    }
  }

  File fileFor(String sha) => File(p.join(dir, sha.substring(0, 2), sha));

  Future<BlobEntry?> entry(String sha) => (db.select(db.blobs)..where((t) => t.sha.equals(sha))).getSingleOrNull();

  Future<BlobEntry?> byOrigin(String origin) async {
    final from = await (db.select(db.blobOrigins)..where((t) => t.origin.equals(origin))).getSingleOrNull();
    return from == null ? null : entry(from.sha);
  }

  static int _lastUse(BlobEntry b) => max(b.createdMs, b.lastReadMs ?? 0);

  /// Notes that someone looked at [b], so [garbageCollect] leaves it. Once a
  /// day is enough: a screensaver would write a row for every photo it shows.
  /// False when the clean-up took it meanwhile.
  Future<bool> opened(BlobEntry b) async {
    final now = _clock().millisecondsSinceEpoch;
    if (now - _lastUse(b) < Duration.millisecondsPerDay) return true;
    return await (db.update(db.blobs)..where((t) => t.sha.equals(b.sha))).write(BlobsCompanion(lastReadMs: Value(now))) > 0;
  }

  /// Saves in progress, by sha: the same image saved twice at once (one
  /// photo twice in an album, fetched by two workers) is written once.
  final Map<String, Future<BlobEntry>> _saving = {};

  /// Stores bytes (idempotent) and records metadata.
  Future<BlobEntry> put(List<int> bytes, {required String mime, String? origin}) async {
    final sha = crypto.sha256.convert(bytes).toString();
    final saved = await (_saving[sha] ??= _put(sha, bytes, mime: mime, origin: origin).whenComplete(() {
      _saving.remove(sha);
    }));
    // Each address, also of a picture that was here already: or it is
    // downloaded again every time someone asks for it there.
    if (origin != null) await db.into(db.blobOrigins).insertOnConflictUpdate(BlobOrigin(origin: origin, sha: sha));
    return saved;
  }

  Future<BlobEntry> _put(String sha, List<int> bytes, {required String mime, String? origin}) async {
    final existing = await entry(sha);
    if (existing != null && fileFor(sha).existsSync() && await opened(existing)) return existing;
    final f = fileFor(sha);
    f.parent.createSync(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(f.path);
    int? w;
    int? h;
    if (mime.startsWith('image/') && await vipsAvailable) {
      (w, h) = await _dims(f.path);
    }
    final row = BlobEntry(
      sha: sha,
      mime: mime,
      bytes: bytes.length,
      width: w,
      height: h,
      origin: existing?.origin ?? origin,
      createdMs: _clock().millisecondsSinceEpoch,
    );
    await db.into(db.blobs).insertOnConflictUpdate(row);
    return row;
  }

  /// Stores an image normalized to at most [maxEdge] px (JPEG), keeping the
  /// original only when vips is unavailable. Used for photo sources so the
  /// store holds display-ready derivatives, not 12 MP originals.
  Future<BlobEntry> putImage(List<int> bytes, {String? origin, int maxEdge = 2048}) async {
    if (!await vipsAvailable) return put(bytes, mime: _sniffMime(bytes), origin: origin);
    final tmpDir = await Directory.systemTemp.createTemp('dearth-img');
    try {
      final input = File(p.join(tmpDir.path, 'in'));
      await input.writeAsBytes(bytes);
      final out = p.join(tmpDir.path, 'out.jpg');
      final r = await _tool('vips', ['thumbnail', input.path, '$out[Q=85,strip]', '$maxEdge', '--size', 'down']);
      if (r.exitCode != 0) {
        _log.warning('vips failed on ${origin ?? 'upload'}: ${r.stderr}');
        return await put(bytes, mime: _sniffMime(bytes), origin: origin);
      }
      return await put(await File(out).readAsBytes(), mime: 'image/jpeg', origin: origin);
    } finally {
      await tmpDir.delete(recursive: true);
    }
  }

  /// Variant edges a request is rounded up to. Each variant is a permanent
  /// file and a vips run, so arbitrary sizes would let any caller mint them
  /// without end; these cover thumbnails through 4K, with the common screen
  /// edges (800, 1080, 1200…) so a full-screen photo isn't decoded larger
  /// than the screen.
  static const List<int> variantEdges = [
    64, 96, 128, 160, 192, 256, 320, 384, 480, 512, 640, 720, 768, 800, 960, 1024, //
    1080, 1200, 1280, 1440, 1600, 1920, 2048, 2160, 2560, 3200, 3840, 4096,
  ];

  static int snapEdge(int px) => variantEdges.firstWhere((e) => e >= px, orElse: () => variantEdges.last);

  /// A cached derivative: fit inside (w,h) or cover-crop, optionally blurred
  /// (pre-blurred screensaver backgrounds, SPEC FR-SSV-04).
  Future<File?> variant(String sha, {int? width, int? height, bool cover = false, bool blur = false}) async {
    final original = fileFor(sha);
    if (!original.existsSync()) return null;
    if ((width == null && height == null && !blur) || !await vipsAvailable) return original;
    final w = snapEdge(width ?? height ?? 640);
    final h = snapEdge(height ?? width ?? 640);
    // The blur is made from a 96 px thumbnail whatever the size asked for:
    // one file per photo.
    final key = blur ? '${sha}_blur.jpg' : '${sha}_${w}x${h}_${cover ? 'c' : 'i'}.jpg';
    final out = File(p.join(dir, 'v', key));
    if (out.existsSync()) return out;
    return _inflight.putIfAbsent(key, () => _makeVariant(original, out, w, h, cover: cover, blur: blur).whenComplete(() {
          _inflight.remove(key);
        }));
  }

  /// Made under another name, then renamed: a file at [out] is always whole,
  /// whoever asks for it meanwhile and whenever the Hub stops.
  Future<File> _makeVariant(File original, File out, int w, int h, {required bool cover, required bool blur}) async {
    final name = p.withoutExtension(out.path);
    final part = File('$name${_partMark}jpg');
    final small = File('$name${_partMark}v');
    Future<bool> vips(List<String> args) async {
      final r = await _tool('vips', args);
      if (r.exitCode != 0) _log.warning('variant ${p.basename(out.path)} failed: ${r.stderr}');
      return r.exitCode == 0;
    }

    try {
      final made = blur
          ? await vips(['thumbnail', original.path, small.path, '96', '--height', '96', '--size', 'down']) &&
              await vips(['gaussblur', small.path, '${part.path}[Q=70,strip]', '4'])
          : await vips(['thumbnail', original.path, '${part.path}[Q=82,strip]', '$w', '--height', '$h', '--size', 'down', if (cover) ...['--crop', 'attention']]);
      return made ? await part.rename(out.path) : original;
    } finally {
      for (final f in [part, small]) {
        if (f.existsSync()) f.deleteSync();
      }
    }
  }

  Future<(int?, int?)> _dims(String path) async {
    try {
      final header = '${(await _tool('vipsheader', ['-a', path])).stdout}';
      int? field(String name) => int.tryParse(RegExp('^$name: (\\d+)', multiLine: true).firstMatch(header)?.group(1) ?? '');
      return (field('width'), field('height'));
    } on ProcessException {
      return (null, null);
    }
  }

  /// Remote images on their way, by address: two displays asking for one
  /// picture share the download.
  final Map<String, Future<BlobEntry?>> _fetching = {};

  /// Fetches a remote image through the Hub (kept by its address).
  Future<BlobEntry?> fetchRemoteImage(Fetcher fetcher, Uri url, {Map<String, String> headers = const {}, int maxEdge = 2048}) {
    final key = url.toString();
    return _fetching[key] ??= _fetchRemote(fetcher, url, key, headers, maxEdge).whenComplete(() {
      _fetching.remove(key);
    });
  }

  Future<BlobEntry?> _fetchRemote(Fetcher fetcher, Uri url, String key, Map<String, String> headers, int maxEdge) async {
    final cached = await byOrigin(key);
    if (cached != null && fileFor(cached.sha).existsSync() && await opened(cached)) return cached;
    return _downloads.run(() async {
      final res = await fetcher.send('image', 'GET', url, headers: {'Accept': 'image/*', ...headers}, timeout: Fetcher.downloadTimeout);
      if (res.bodyBytes.length > maxUploadBytes) throw ProviderException('image', 'Image too large');
      final type = res.headers['content-type'] ?? _sniffMime(res.bodyBytes);
      if (!type.startsWith('image/')) throw ProviderException('image', 'Not an image ($type)');
      return putImage(res.bodyBytes, origin: key, maxEdge: maxEdge);
    });
  }

  /// Deletes the blobs (and variants) no row references and nobody opened for
  /// [minAge], or [webAge] for one from a web address: a recipe seen in search
  /// shows its picture with no row pointing at it.
  Future<int> garbageCollect(Set<String> referenced, {Duration minAge = const Duration(days: 7), Duration webAge = const Duration(days: 90)}) async {
    final now = _clock().millisecondsSinceEpoch;
    final cutoff = now - minAge.inMilliseconds;
    final webCutoff = now - webAge.inMilliseconds;
    final unused = [
      for (final b in await db.select(db.blobs).get())
        if (!referenced.contains(b.sha) && _lastUse(b) <= (b.origin == null ? cutoff : webCutoff)) b.sha,
    ];
    if (unused.isEmpty) return 0;
    final variants = <String, List<File>>{};
    for (final f in Directory(p.join(dir, 'v')).listSync().whereType<File>()) {
      (variants[p.basename(f.path).split('_').first] ??= []).add(f);
    }
    var removed = 0;
    for (var i = 0; i < unused.length; i += 200) {
      final some = unused.sublist(i, min(i + 200, unused.length));
      final gone = await db.transaction(() async {
        // Looked at again: one opened since the list was made stays.
        final rows = await (db.delete(db.blobs)..where((t) => t.sha.isIn(some) & (t.lastReadMs.isNull() | t.lastReadMs.isSmallerOrEqualValue(cutoff)))).goAndReturn();
        final shas = [for (final b in rows) b.sha];
        await (db.delete(db.blobOrigins)..where((t) => t.sha.isIn(shas))).go();
        return shas;
      });
      for (final sha in gone) {
        if (_saving.containsKey(sha)) continue; // coming back in this moment
        for (final f in [fileFor(sha), ...?variants[sha]]) {
          if (f.existsSync()) f.deleteSync();
        }
      }
      removed += gone.length;
    }
    return removed;
  }

  static String _sniffMime(List<int> b) {
    if (b.length > 3 && b[0] == 0xFF && b[1] == 0xD8) return 'image/jpeg';
    if (b.length > 8 && b[0] == 0x89 && b[1] == 0x50) return 'image/png';
    if (b.length > 12 && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50) return 'image/webp';
    if (b.length > 12 && String.fromCharCodes(b.sublist(4, 8)) == 'ftyp') return 'image/heic';
    if (b.length > 3 && b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33) return 'audio/mpeg';
    return 'application/octet-stream';
  }

  static String mimeForPath(String path) => switch (p.extension(path).toLowerCase()) {
        '.jpg' || '.jpeg' => 'image/jpeg',
        '.png' => 'image/png',
        '.webp' => 'image/webp',
        '.heic' || '.heif' => 'image/heic',
        '.gif' => 'image/gif',
        '.mp3' => 'audio/mpeg',
        '.m4a' || '.aac' => 'audio/mp4',
        '.ogg' || '.opus' => 'audio/ogg',
        '.flac' => 'audio/flac',
        '.wav' => 'audio/wav',
        _ => 'application/octet-stream',
      };
}

/// Runs [places] pieces of work at once; the rest wait their turn, first come
/// first served.
class _Queue {
  _Queue(int places, {this.patience}) : _free = places;

  /// Work that takes longer carries on but gives up its place, so a site that
  /// doesn't answer can't hold up the others.
  final Duration? patience;
  int _free;
  final Queue<Completer<void>> _waiting = Queue();

  Future<T> run<T>(Future<T> Function() work) async {
    if (_free > 0) {
      _free--;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    var holding = true;
    void leave() {
      if (!holding) return;
      holding = false;
      if (_waiting.isEmpty) {
        _free++;
      } else {
        _waiting.removeFirst().complete();
      }
    }

    final timer = patience == null ? null : Timer(patience!, leave);
    try {
      return await work();
    } finally {
      timer?.cancel();
      leave();
    }
  }
}
