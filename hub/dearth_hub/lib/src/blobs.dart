import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart' show BooleanExpressionOperators, ComparableExpr, Value;
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import 'posix_perm.dart';

final _log = Logger('blobs');

/// A remote image is cached by its address plus a hash of the request headers
/// that reached it: an authenticated photo source fetch and a headerless
/// `/api/img` request must never share a cache row or in-flight download, and
/// neither may raw credentials appear in `blob_origins`.
String _remoteImageKey(Uri url, Map<String, String> headers) {
  if (headers.isEmpty) return url.toString();
  final canonical = [for (final e in headers.entries) '${e.key.toLowerCase()}:${e.value}']..sort();
  final digest = crypto.sha256.convert(utf8.encode(canonical.join('\n'))).toString();
  return '${url.toString()}|headers=$digest';
}

/// Whether [e] is a response-size refusal from [Fetcher] or this store.
bool _tooLarge(ProviderException e) => e.status == 413 || e.message.toLowerCase().contains('too large');

/// Aborts a GC pass before commit so a shutdown leaves rows and files intact
/// for the next maintenance pass.
class _GcStopped implements Exception {
  const _GcStopped();
}

final bool _isPosix = !Platform.isWindows;

int statSyncMode(String path) => File(path).statSync().mode;

bool _chmod(String path, String mode) {
  if (!_isPosix) return true;
  final numeric = int.parse(mode, radix: 8);
  if (setPosixMode(path, numeric)) return true;
  try {
    return Process.runSync('chmod', [mode, path]).exitCode == 0;
  } on Object {
    return false;
  }
}

/// Creates [dir] (and missing parents) at mode 0700 from the instant it exists
/// on POSIX (a private umask), and tightens an existing folder best effort.
void _preparePrivateDir(Directory dir) {
  if (!_isPosix) {
    dir.createSync(recursive: true);
    return;
  }
  if (dir.existsSync()) {
    // Fast path: most calls repeat the same already-private directory.
    if ((dir.statSync().mode & 0x1FF) == 0x1C0) return;
    _chmod(dir.path, '700');
    return;
  }
  final r = Process.runSync('sh', ['-c', r'umask 077 && mkdir -p -- "$1"', 'dearth-private-dir', dir.path]);
  if (r.exitCode != 0) throw FileSystemException('Could not create a private blob folder', dir.path);
  _chmod(dir.path, '700');
}

/// Creates [file] empty inside an already-private parent directory; the final
/// blob/variant file is tightened to 0600 after it is renamed into place.
void _createPrivateTemp(File file) {
  if (file.existsSync()) file.deleteSync();
  if (createPrivateFile(file.path)) return;
  if (_isPosix) {
    final r = Process.runSync('sh', ['-c', r'umask 077 && set -C && : > "$1"', 'dearth-private-file', file.path]);
    if (r.exitCode != 0) throw FileSystemException('Could not create a private blob file', file.path);
    _chmod(file.path, '600');
    return;
  }
  file.createSync(exclusive: true);
}

/// Tightens existing blob folders/files created under an older permissive
/// umask, best effort, skipping entries already at the right mode.
void _tightenTree(Directory root) {
  if (!_isPosix || !root.existsSync()) return;
  final dirs = <String>[];
  final files = <String>[];
  void walk(Directory d) {
    if ((d.statSync().mode & 0x1FF) != 0x1C0) dirs.add(d.path);
    for (final e in d.listSync(followLinks: false)) {
      if (e is Directory) {
        walk(e);
      } else if (e is File && (e.statSync().mode & 0x1FF) != 0x180) {
        files.add(e.path);
      }
    }
  }

  try {
    walk(root);
  } on FileSystemException {
    // A file may be pruned concurrently; the next pass catches the rest.
  }
  void chmodAll(List<String> paths, String mode) {
    for (var i = 0; i < paths.length; i += 200) {
      try {
        Process.runSync('chmod', [mode, ...paths.sublist(i, min(i + 200, paths.length))]);
      } on Object {
        // Best effort.
      }
    }
  }

  chmodAll(dirs, '700');
  chmodAll(files, '600');
}

/// Runs a command-line tool to its end, as [Process.run] does.
typedef RunTool = Future<ProcessResult> Function(String executable, List<String> arguments);

/// Content-addressed blob store + libvips derivative pipeline (SPEC §14.4).
class BlobStore {
  BlobStore(this.db, this.dir, {bool useVips = true, RunTool? run, this.slowDownload = const Duration(seconds: 5), this.vipsTimeout = const Duration(seconds: 60), DateTime Function()? clock})
      : _run = run ?? Process.run,
        _defaultRun = run == null,
        _clock = clock ?? DateTime.now,
        _vips = useVips ? null : Future.value(false),
        // A download holds its slot until it ends or Fetcher's timeout aborts
        // it: patience no longer lets a slow site exceed the bound (HUB-5).
        _downloads = _Queue(4) {
    _preparePrivateDir(Directory(dir));
    final variants = Directory(p.join(dir, 'v'));
    _preparePrivateDir(variants);
    // Left by a Hub that stopped while one was being made.
    for (final f in variants.listSync().whereType<File>()) {
      if (p.basename(f.path).contains(_partMark)) f.deleteSync();
    }
    // Upload temp files and interrupted content shard writes (OPS-18).
    final tmp = Directory(p.join(dir, '.tmp'));
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    for (final shard in Directory(dir).listSync().whereType<Directory>()) {
      final n = p.basename(shard.path);
      if (n.length != 2 || n == 'v') continue;
      for (final f in shard.listSync().whereType<File>()) {
        if (p.basename(f.path).contains('.tmp')) f.deleteSync();
      }
    }
    _tightenTree(Directory(dir));
  }

  final DearthDb db;
  final String dir;
  final RunTool _run;
  final bool _defaultRun;

  /// Kept for callers/tests; downloads now hold their slot until they end.
  final Duration slowDownload;
  final Duration vipsTimeout;
  final DateTime Function() _clock;
  Future<bool>? _vips;

  /// Forty recipe cards ask for forty pictures at once (SPEC §14.4).
  final _Queue _downloads;
  final _Queue _tools = _Queue(4);

  /// Bounded concurrent upload/vips pipelines; the rest wait their turn so a
  /// paired device cannot open dozens of temp files and CPU-heavy jobs at once.
  final _Queue _uploads = _Queue(4);

  Future<ProcessResult> _tool(String executable, List<String> args) => _tools.run(() async {
        if (!_defaultRun) return _run(executable, args).timeout(vipsTimeout);
        // The real Process.run has no timeout or kill: a hung vips would
        // otherwise hold one of the four tool slots forever (HUB-5). On POSIX
        // run under a private umask so derivative files are created 0600.
        final p = _isPosix
            ? await Process.start('sh', ['-c', r'umask 077 && exec "$@"', 'dearth-tool', executable, ...args])
            : await Process.start(executable, args);
        final out = p.stdout.transform(utf8.decoder).join();
        final err = p.stderr.transform(utf8.decoder).join();
        final code = p.exitCode;
        try {
          final values = await Future.wait<Object>([code, out, err]).timeout(vipsTimeout);
          return ProcessResult(p.pid, values[0] as int, values[1] as String, values[2] as String);
        } on TimeoutException {
          p.kill(ProcessSignal.sigkill);
          unawaited(code.catchError((Object _) => -9));
          throw TimeoutException('vips ${args.first} timed out', vipsTimeout);
        }
      });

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

  /// Whether the content-addressed file for [sha] exists and its bytes hash
  /// to [sha]. Callers use this before trusting a reference or skipping an
  /// upload; it reads the file without rewriting trusted blobs.
  Future<bool> verifyFile(String sha) async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(sha)) return false;
    final file = fileFor(sha);
    if (!file.existsSync()) return false;
    final digest = _FileDigest();
    try {
      await for (final chunk in file.openRead()) {
        digest.add(chunk);
      }
      digest.close();
    } on FileSystemException {
      return false;
    }
    return digest.value.toString() == sha;
  }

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

  /// MIME types a browser may render inline. Everything else is served as a
  /// download with a sandbox CSP (SEC-5): SVG/HTML can carry script and must
  /// never run on the Hub's origin. Safe audio types (voice clips/recordings)
  /// stay inline so media elements can play them without a download.
  /// Derived from the shared core allowlist so the Hub and app cannot drift.
  static final Set<String> inlineImageMimes = {for (final m in kInlineBlobMimes) if (m.startsWith('image/')) m};
  static final Set<String> inlineAudioMimes = {for (final m in kInlineBlobMimes) if (m.startsWith('audio/')) m};
  static const Set<String> inlineMimes = kInlineBlobMimes;

  static String _mimeBase(String mime) => mime.toLowerCase().split(';').first.trim();

  static bool isInlineMime(String mime) => kInlineBlobMimes.contains(_mimeBase(mime));

  static String safeMime(String mime) => safeBlobMime(mime);

  /// Streams an upload to a temporary file under a hard byte cap, sniffs the
  /// real MIME from magic bytes, normalizes allowed images when asked, then
  /// stores it content-addressed (SEC-5/HUB-5). Memory use stays bounded by
  /// the chunk size rather than the upload size.
  Future<BlobEntry> putUpload(
    Stream<List<int>> stream, {
    required String requestedMime,
    String? origin,
    int maxBytes = maxUploadBytes,
    bool normalize = false,
    bool allowNonImage = false,
    int maxEdge = 2048,
    String? expectedSha,
  }) =>
      _uploads.run(() => _putUpload(stream, requestedMime: requestedMime, origin: origin, maxBytes: maxBytes, normalize: normalize, allowNonImage: allowNonImage, maxEdge: maxEdge, expectedSha: expectedSha));

  Future<BlobEntry> _putUpload(
    Stream<List<int>> stream, {
    required String requestedMime,
    String? origin,
    required int maxBytes,
    required bool normalize,
    required bool allowNonImage,
    required int maxEdge,
    String? expectedSha,
  }) async {
    final tmpDir = Directory(p.join(dir, '.tmp'));
    _preparePrivateDir(tmpDir);
    final input = File(p.join(tmpDir.path, 'upload-${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}'));
    _createPrivateTemp(input);
    IOSink? out;
    var total = 0;
    final prefix = BytesBuilder(copy: false);
    try {
      out = input.openWrite();
      await for (final chunk in stream) {
        total += chunk.length;
        if (total > maxBytes) throw const FormatException('Upload too large');
        if (prefix.length < 32) prefix.add(chunk.take(32 - prefix.length).toList());
        out.add(chunk);
      }
      await out.close();
      out = null;
      final sniffed = sniffMime(prefix.takeBytes());
      final isImage = inlineImageMimes.contains(sniffed);
      if (!isImage && !allowNonImage) {
        throw const FormatException('Only JPEG, PNG, WebP, GIF, HEIC and AVIF images are accepted');
      }
      final requested = _mimeBase(requestedMime);
      final mime = isImage ? sniffed : (requested.startsWith('image/') ? 'application/octet-stream' : safeMime(requested));
      if (isImage && normalize && await vipsAvailable) {
        final outFile = File('${input.path}.out.jpg');
        _createPrivateTemp(outFile);
        try {
          final r = await _tool('vips', ['thumbnail', input.path, '${outFile.path}[Q=85,strip]', '$maxEdge', '--size', 'down']);
          if (r.exitCode == 0 && outFile.existsSync()) {
            _chmod(outFile.path, '600');
            return await _storeFile(outFile, mime: 'image/jpeg', origin: origin, expectedSha: expectedSha);
          }
          _log.warning('vips failed on ${origin ?? 'upload'}: ${r.stderr}');
        } on Object catch (e) {
          _log.warning('vips failed on ${origin ?? 'upload'}: $e');
        } finally {
          if (outFile.existsSync()) outFile.deleteSync();
        }
      }
      return await _storeFile(input, mime: mime, origin: origin, expectedSha: expectedSha);
    } finally {
      await out?.close();
      if (input.existsSync()) input.deleteSync();
    }
  }

  /// Stores a complete temp file content-addressed, hashing incrementally.
  Future<BlobEntry> _storeFile(File input, {required String mime, String? origin, String? expectedSha}) async {
    final digest = _FileDigest();
    await for (final chunk in input.openRead()) {
      digest.add(chunk);
    }
    digest.close();
    final sha = digest.value.toString();
    if (expectedSha != null && expectedSha != sha) throw const FormatException('The bytes don’t match the expected sha');
    // Register the whole rename + dims + row insert in the same per-sha
    // in-flight map `put` uses, so GC cannot collect the old row/file while
    // this upload is replacing it (HUB-5/OPS-2).
    final saved = await (_saving[sha] ??= _storeHashedFile(sha, input, mime: mime, origin: origin).whenComplete(() {
      _saving.remove(sha);
    }));
    // Each address, also of a picture that was here already: or it is
    // downloaded again every time someone asks for it there.
    if (origin != null) await db.into(db.blobOrigins).insertOnConflictUpdate(BlobOrigin(origin: origin, sha: sha));
    return saved;
  }

  Future<BlobEntry> _storeHashedFile(String sha, File input, {required String mime, String? origin}) async {
    final existing = await entry(sha);
    final dest = fileFor(sha);
    // A row and a file that exist are not enough: a damaged file must be
    // replaced by this upload instead of being trusted because it is there.
    if (existing != null && await opened(existing) && await verifyFile(sha)) return existing;
    _preparePrivateDir(dest.parent);
    final tmp = File('${dest.path}.tmp.$pid.${Random().nextInt(1 << 30)}');
    try {
      _createPrivateTemp(tmp);
      await input.copy(tmp.path);
      try {
        tmp.renameSync(dest.path);
      } on FileSystemException {
        // Windows will not rename over a corrupt existing file; POSIX replaces
        // it atomically, which is the normal path.
        if (dest.existsSync()) dest.deleteSync();
        tmp.renameSync(dest.path);
      }
      _chmod(dest.path, '600');
    } on Object {
      if (tmp.existsSync()) tmp.deleteSync();
      rethrow;
    }
    final bytes = input.lengthSync();
    int? w;
    int? h;
    if (inlineImageMimes.contains(mime) && await vipsAvailable) (w, h) = await _dims(dest.path);
    final row = BlobEntry(
      sha: sha,
      mime: mime,
      bytes: bytes,
      width: w,
      height: h,
      origin: existing?.origin ?? origin,
      createdMs: _clock().millisecondsSinceEpoch,
    );
    await db.into(db.blobs).insertOnConflictUpdate(row);
    return row;
  }

  /// Stores bytes (idempotent) and records metadata. The MIME is normalized
  /// against the inline allowlist at storage time (SEC-5) so legacy callers,
  /// admin imports and backup restores cannot persist HTML/SVG as renderable.
  Future<BlobEntry> put(List<int> bytes, {required String mime, String? origin}) async {
    final safe = safeMime(mime);
    final sha = crypto.sha256.convert(bytes).toString();
    final saved = await (_saving[sha] ??= _put(sha, bytes, mime: safe, origin: origin).whenComplete(() {
      _saving.remove(sha);
    }));
    // Each address, also of a picture that was here already: or it is
    // downloaded again every time someone asks for it there.
    if (origin != null) await db.into(db.blobOrigins).insertOnConflictUpdate(BlobOrigin(origin: origin, sha: sha));
    return saved;
  }

  Future<BlobEntry> _put(String sha, List<int> bytes, {required String mime, String? origin}) async {
    final existing = await entry(sha);
    if (existing != null && await opened(existing) && await verifyFile(sha)) return existing;
    final f = fileFor(sha);
    _preparePrivateDir(f.parent);
    final tmp = File('${f.path}.tmp');
    _createPrivateTemp(tmp);
    await tmp.writeAsBytes(bytes, flush: true);
    try {
      await tmp.rename(f.path);
    } on FileSystemException {
      if (f.existsSync()) f.deleteSync();
      await tmp.rename(f.path);
    }
    _chmod(f.path, '600');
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
    final fallbackMime = inlineImageMimes.contains(sniffMime(bytes)) ? sniffMime(bytes) : 'application/octet-stream';
    if (!await vipsAvailable) return put(bytes, mime: fallbackMime, origin: origin);
    // Temp files live under the data directory, not /tmp: the container's
    // /tmp is a small read-only-root tmpfs shared with vips and uploads.
    final tmpRoot = Directory(p.join(dir, '.tmp'));
    _preparePrivateDir(tmpRoot);
    final tmpDir = tmpRoot.createTempSync('img-');
    _chmod(tmpDir.path, '700');
    try {
      final input = File(p.join(tmpDir.path, 'in'));
      _createPrivateTemp(input);
      await input.writeAsBytes(bytes);
      final out = p.join(tmpDir.path, 'out.jpg');
      _createPrivateTemp(File(out));
      final r = await _tool('vips', ['thumbnail', input.path, '$out[Q=85,strip]', '$maxEdge', '--size', 'down']);
      if (r.exitCode != 0) {
        _log.warning('vips failed on ${origin ?? 'upload'}: ${r.stderr}');
        return await put(bytes, mime: fallbackMime, origin: origin);
      }
      _chmod(out, '600');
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
    _preparePrivateDir(out.parent);
    final name = p.withoutExtension(out.path);
    final part = File('$name${_partMark}jpg');
    final small = File('$name${_partMark}v');
    // Only the file the first vips step writes exists up front; the blur's
    // second step gets its private part created when it starts.
    _createPrivateTemp(blur ? small : part);
    Future<bool> vips(List<String> args) async {
      try {
        final r = await _tool('vips', args);
        if (r.exitCode != 0) _log.warning('variant ${p.basename(out.path)} failed: ${r.stderr}');
        return r.exitCode == 0;
      } on Object catch (e) {
        _log.warning('variant ${p.basename(out.path)} failed: $e');
        return false;
      }
    }

    Future<bool> makeBlur() async {
      if (!await vips(['thumbnail', original.path, small.path, '96', '--height', '96', '--size', 'down'])) return false;
      _createPrivateTemp(part);
      return vips(['gaussblur', small.path, '${part.path}[Q=70,strip]', '4']);
    }

    try {
      final made = blur ? await makeBlur() : await vips(['thumbnail', original.path, '${part.path}[Q=82,strip]', '$w', '--height', '$h', '--size', 'down', if (cover) ...['--crop', 'attention']]);
      if (made) _chmod(part.path, '600');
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
    } on Object {
      return (null, null);
    }
  }

  /// Remote images on their way, by address: two displays asking for one
  /// picture share the download.
  final Map<String, _RemoteFetch> _fetching = {};

  Future<BlobEntry?> _cachedRemote(String key) async {
    final cached = await byOrigin(key);
    if (cached == null || !fileFor(cached.sha).existsSync()) return null;
    return await opened(cached) ? cached : null;
  }

  /// Fetches a remote image through the Hub (kept by its address).
  ///
  /// When [quota] is supplied, the per-caller allowance is checked and reserved
  /// here only on a real cache miss (a cached hit stays free), and settled
  /// against the shared fetch's downloaded bytes: one in-flight fetch owns at
  /// most one reservation/charge, even when a job or another display started
  /// it (SEC-5/SEC-17).
  Future<BlobEntry?> fetchRemoteImage(
    Fetcher fetcher,
    Uri url, {
    Map<String, String> headers = const {},
    int maxEdge = 2048,
    int maxBytes = maxUploadBytes,
    void Function(int bytes)? onRawBytes,
    UploadQuota? quota,
    String? deviceId,
    String? deviceRole,
  }) async {
    final key = _remoteImageKey(url, headers);
    final cached = await _cachedRemote(key);
    if (cached != null) {
      onRawBytes?.call(0);
      return cached;
    }
    UploadReservation? reservation;
    if (quota != null) {
      if (deviceId == null || deviceRole == null) {
        throw ArgumentError('deviceId and deviceRole are required with quota');
      }
      // Reserve synchronously before handing off to the shared fetch so a
      // burst cannot all pass the quota check before bytes are accounted.
      reservation = quota.reserve(deviceId, deviceRole);
    }
    final held = reservation;
    var quotaLimited = false;
    try {
      var fetch = _fetching[key];
      if (fetch == null) {
        // A job/no-quota fetch starts with the largest byte cap a quota caller
        // can ever reserve (maxUploadBytes); a joining quota caller's own
        // reservation still bounds what it may claim/settle below.
        final cap = maxBytes > maxUploadBytes ? maxUploadBytes : maxBytes;
        final limit = held != null && held.reservedBytes < cap ? held.reservedBytes : cap;
        final holder = _RemoteFetch(limit, quotaLimited: held != null);
        holder.future = _fetchRemote(fetcher, url, key, headers, maxEdge, limit).whenComplete(() {
          if (identical(_fetching[key], holder)) _fetching.remove(key);
        });
        _fetching[key] = fetch = holder;
      }
      quotaLimited = fetch.quotaLimited;
      final owns = held != null && fetch.claimReservation(held);
      if (held != null && !owns) held.release();
      final result = await fetch.future;
      onRawBytes?.call(result.rawBytes);
      if (owns) {
        if (result.rawBytes > 0) {
          // A shared fetch may have been started without quota (or with a
          // larger reservation): never charge beyond this caller's hold or
          // let its used bytes exceed the daily allowance (SEC-17).
          if (result.rawBytes > held.reservedBytes) {
            held.release();
            throw StateError('Image is larger than the remaining upload quota; try again tomorrow');
          }
          held.commit(result.rawBytes);
        } else {
          held.release();
        }
      }
      return result.entry;
    } on ProviderException catch (e) {
      // A quota holder's small remaining allowance is the fetch's own byte
      // cap; the route maps this like any other quota refusal, not a 502.
      if (held != null && quotaLimited && _tooLarge(e)) {
        throw StateError('Image is larger than the remaining upload quota; try again tomorrow');
      }
      rethrow;
    } finally {
      held?.release();
    }
  }

  Future<_RemoteImage> _fetchRemote(Fetcher fetcher, Uri url, String key, Map<String, String> headers, int maxEdge, int maxBytes) async {
    final cached = await _cachedRemote(key);
    if (cached != null) return _RemoteImage(cached, 0);
    return _downloads.run(() async {
      final http.Response res;
      try {
        res = await fetcher.send(
          'image',
          'GET',
          url,
          headers: {'Accept': 'image/*', ...headers},
          timeout: Fetcher.downloadTimeout,
          maxBytes: maxBytes,
        );
      } on ProviderException catch (e) {
        if (_tooLarge(e)) throw ProviderException('image', 'Image too large', status: e.status);
        rethrow;
      }
      if (res.bodyBytes.length > maxBytes) throw ProviderException('image', 'Image too large');
      final sniffed = sniffMime(res.bodyBytes);
      if (!inlineImageMimes.contains(sniffed)) throw ProviderException('image', 'Not an allowed image (${res.headers['content-type'] ?? sniffed})');
      final entry = await putImage(res.bodyBytes, origin: key, maxEdge: maxEdge);
      return _RemoteImage(entry, res.bodyBytes.length);
    });
  }

  /// Test-only hook awaited for each collected sha after the delete transaction
  /// commits and before the post-commit file move.
  Future<void> Function(String sha)? debugBeforeTrash;

  /// Deletes the blobs (and variants) no row references and nobody opened for
  /// [minAge], or [webAge] for one from a web address: a recipe seen in search
  /// shows its picture with no row pointing at it.
  ///
  /// When [referenceScan] is supplied, the reference set is recomputed inside
  /// the same DB transaction that deletes the blob rows; files are moved to
  /// trash only after that transaction commits. A concurrent import/restore
  /// therefore either commits its references before the scan (the blobs stay)
  /// or sees the blobs gone and refuses its import — never a dangling ref.
  Future<int> garbageCollect(
    Set<String> referenced, {
    Duration minAge = const Duration(days: 7),
    Duration webAge = const Duration(days: 90),
    Future<Set<String>> Function()? referenceScan,
    bool Function()? shouldStop,
  }) async {
    bool stopped() => shouldStop?.call() ?? false;
    if (stopped()) return 0;
    final now = _clock().millisecondsSinceEpoch;
    // Prune trash older than a day: readers that raced a delete are long done.
    final trashRoot = Directory(p.join(dir, '.trash'));
    if (trashRoot.existsSync()) {
      for (final d in trashRoot.listSync().whereType<Directory>()) {
        if (stopped()) return 0;
        final stamp = int.tryParse(p.basename(d.path));
        if (stamp != null && now - stamp * 1000 > const Duration(days: 1).inMilliseconds) {
          try {
            d.deleteSync(recursive: true);
          } on Object {
            // still open somewhere; try next time
          }
        }
      }
    }
    if (stopped()) return 0;
    final cutoff = now - minAge.inMilliseconds;
    final webCutoff = now - webAge.inMilliseconds;
    final variants = <String, List<File>>{};
    for (final f in Directory(p.join(dir, 'v')).listSync().whereType<File>()) {
      (variants[p.basename(f.path).split('_').first] ??= []).add(f);
    }
    late final List<String> gone;
    try {
      gone = await db.transaction(() async {
        if (stopped()) throw const _GcStopped();
        final refs = referenceScan == null ? referenced : await referenceScan();
        if (stopped()) throw const _GcStopped();
        final unused = [
          for (final b in await db.select(db.blobs).get())
            if (!refs.contains(b.sha) && !_saving.containsKey(b.sha) && _lastUse(b) <= (b.origin == null ? cutoff : webCutoff)) b.sha,
        ];
        if (unused.isEmpty) return const <String>[];
        final deleted = <String>[];
        for (var i = 0; i < unused.length; i += 200) {
          // Stop between delete batches rolls the whole transaction back, so
          // no rows are lost and the next maintenance pass simply retries.
          if (stopped()) throw const _GcStopped();
          final some = unused.sublist(i, min(i + 200, unused.length));
          // Looked at again or re-created since the list was made: stays.
          final rows = await (db.delete(db.blobs)
                ..where((t) =>
                    t.sha.isIn(some) &
                    t.createdMs.isSmallerOrEqualValue(cutoff) &
                    (t.lastReadMs.isNull() | t.lastReadMs.isSmallerOrEqualValue(cutoff))))
              .goAndReturn();
          final shas = [for (final b in rows) b.sha];
          if (shas.isEmpty) continue;
          await (db.delete(db.blobOrigins)..where((t) => t.sha.isIn(shas))).go();
          deleted.addAll(shas);
        }
        return deleted;
      });
    } on _GcStopped {
      return 0;
    }
    // Unlink/move files only after the rows are committed, so a reader can
    // never follow a live row to a file whose delete transaction rolled back.
    // Every committed deletion must finish its move (a stop check here would
    // orphan files whose rows are already gone); the loop is local renames.
    for (final sha in gone) {
      final hook = debugBeforeTrash;
      if (hook != null) await hook(sha);
      // Check the in-flight save map and live rows under the write transaction
      // so a concurrent upload/restore that re-created this sha (or is about
      // to insert its row) keeps its freshly renamed file.
      if (_saving.containsKey(sha)) continue;
      await db.transaction(() async {
        if (_saving.containsKey(sha)) return;
        if (await entry(sha) != null) return;
        if (_saving.containsKey(sha)) return;
        for (final f in [fileFor(sha), ...?variants[sha]]) {
          if (!f.existsSync()) continue;
          // Move to a trash folder with a grace period instead of deleting
          // under an in-flight reader (HUB-5); next GC prunes old trash.
          try {
            final trash = Directory(p.join(dir, '.trash', '${now ~/ 1000}'));
            _preparePrivateDir(trash);
            final target = p.join(trash.path, '${Random().nextInt(1 << 30)}-${p.basename(f.path)}');
            f.renameSync(target);
            if ((statSyncMode(target) & 0x1FF) != 0x180) _chmod(target, '600');
          } on Object {
            try {
              f.deleteSync();
            } on Object {
              // A reader still has it; it will disappear on a later pass.
            }
          }
        }
      });
    }
    return gone.length;
  }

  /// Magic-byte MIME sniffing used for uploads and remote images (SEC-5).
  static String sniffMime(List<int> b) {
    if (b.length >= 2 && b[0] == 0xFF && b[1] == 0xD8) return 'image/jpeg';
    if (b.length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return 'image/png';
    if (b.length > 12 && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50) return 'image/webp';
    if (b.length > 6 && String.fromCharCodes(b.sublist(0, 4)) == 'GIF8') return 'image/gif';
    if (b.length > 12 && String.fromCharCodes(b.sublist(4, 8)) == 'ftyp') {
      final brand = String.fromCharCodes(b.sublist(8, 12));
      if (brand.startsWith('avif')) return 'image/avif';
      if (brand.startsWith('heic') || brand.startsWith('heix') || brand.startsWith('mif1')) return 'image/heic';
    }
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

/// Result of one shared remote-image fetch: the stored entry (if any) and the
/// raw bytes downloaded (0 on a cache hit), for quota accounting.
class _RemoteImage {
  const _RemoteImage(this.entry, this.rawBytes);
  final BlobEntry? entry;
  final int rawBytes;
}

/// One in-flight remote image shared by concurrent callers; at most one
/// caller's upload reservation is attached and settled for it.
class _RemoteFetch {
  _RemoteFetch(this.limit, {required this.quotaLimited});
  final int limit;
  final bool quotaLimited;
  late Future<_RemoteImage> future;
  UploadReservation? _owner;

  bool claimReservation(UploadReservation reservation) {
    if (_owner != null) return false;
    _owner = reservation;
    return true;
  }
}

/// Runs [places] pieces of work at once; the rest wait their turn, first come
/// first served.
class _Queue {
  _Queue(int places) : _free = places;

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

    try {
      return await work();
    } finally {
      leave();
    }
  }
}


/// Incremental SHA-256 over streamed chunks.
class _FileDigest {
  // ignore: close_sinks -- closed by close() after the file has been read
  final _collect = _Collect();
  late final ByteConversionSink _sink = crypto.sha256.startChunkedConversion(_collect);

  void add(List<int> chunk) => _sink.add(chunk);
  void close() => _sink.close();
  crypto.Digest get value => _collect.value!;
}

class _Collect implements Sink<crypto.Digest> {
  crypto.Digest? value;
  @override
  void add(crypto.Digest data) => value = data;
  @override
  void close() {}
}

/// Per-device upload allowance (SEC-5/SEC-17): a paired device cannot fill
/// the Hub's disk or repeatedly trigger image processing. Sliding 24-hour
/// window, with least privilege for kid rooms. Check-and-charge is atomic via
/// [reserve], so concurrent uploads cannot all pass the same check; a
/// reservation refunds on failure and settles on committed raw bytes.
class UploadQuota {
  UploadQuota({
    this.kidBytes = 20 << 20,
    this.otherBytes = 100 << 20,
    this.kidFiles = 100,
    this.otherFiles = 500,
    this.maxInFlightPerDevice = 2,
    this.maxInFlightGlobal = 8,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;
  final int kidBytes, otherBytes, kidFiles, otherFiles;
  final int maxInFlightPerDevice, maxInFlightGlobal;
  final DateTime Function() _clock;
  final Map<String, ({int day, int bytes, int files})> _used = {};
  final Map<String, ({int day, int bytes, int files})> _reserved = {};
  final Map<String, int> _inFlight = {};
  int _inFlightTotal = 0;

  int _day() {
    final t = _clock().toUtc();
    return t.year * 10000 + t.month * 100 + t.day;
  }

  ({int bytes, int files}) used(String deviceId) {
    final u = _used[deviceId];
    if (u == null || u.day != _day()) return (bytes: 0, files: 0);
    return (bytes: u.bytes, files: u.files);
  }

  ({int bytes, int files}) _live(String deviceId) {
    final u = used(deviceId);
    final r = _reserved[deviceId];
    final day = _day();
    final rb = r == null || r.day != day ? 0 : r.bytes;
    final rf = r == null || r.day != day ? 0 : r.files;
    return (bytes: u.bytes + rb, files: u.files + rf);
  }

  ({int bytes, int files}) remaining(String deviceId, String role) {
    final u = _live(deviceId);
    final kid = role == DeviceRole.kidRoom || role == DeviceRole.custom || !DeviceRole.isValid(role);
    return (
      bytes: (kid ? kidBytes : otherBytes) - u.bytes,
      files: (kid ? kidFiles : otherFiles) - u.files,
    );
  }

  void check(String deviceId, String role) {
    final left = remaining(deviceId, role);
    if (left.bytes <= 0 || left.files <= 0) throw StateError('Upload quota exceeded; try again tomorrow');
  }

  /// Atomically checks the allowance and reserves one file plus [bytes]
  /// (or up to the remaining/max upload allowance when unknown) before the
  /// stream is read. Throws [StateError] when the quota or concurrency cap is
  /// reached; the caller must [UploadReservation.commit] or [release].
  UploadReservation reserve(String deviceId, String role, {int? bytes}) {
    final left = remaining(deviceId, role);
    if (left.bytes <= 0 || left.files <= 0) throw StateError('Upload quota exceeded; try again tomorrow');
    if ((_inFlight[deviceId] ?? 0) >= maxInFlightPerDevice || _inFlightTotal >= maxInFlightGlobal) {
      throw StateError('Too many uploads at once; wait for one to finish');
    }
    final wanted = bytes == null || bytes < 0 ? (left.bytes < BlobStore.maxUploadBytes ? left.bytes : BlobStore.maxUploadBytes) : bytes;
    if (wanted > left.bytes) throw StateError('Upload quota exceeded; try again tomorrow');
    final day = _day();
    final r = _reserved[deviceId];
    final ({int bytes, int files}) prev = r == null || r.day != day ? (bytes: 0, files: 0) : (bytes: r.bytes, files: r.files);
    _reserved[deviceId] = (day: day, bytes: prev.bytes + wanted, files: prev.files + 1);
    _inFlight[deviceId] = (_inFlight[deviceId] ?? 0) + 1;
    _inFlightTotal++;
    if (_reserved.length > 10000) _reserved.removeWhere((_, v) => v.day != day);
    return UploadReservation._(this, deviceId, wanted);
  }

  void _settle(String deviceId, int reservedBytes, {int? actualBytes}) {
    final day = _day();
    final r = _reserved[deviceId];
    if (r != null && r.day == day) {
      final leftBytes = r.bytes - reservedBytes;
      final leftFiles = r.files - 1;
      if (leftBytes <= 0 && leftFiles <= 0) {
        _reserved.remove(deviceId);
      } else {
        _reserved[deviceId] = (day: day, bytes: leftBytes < 0 ? 0 : leftBytes, files: leftFiles < 0 ? 0 : leftFiles);
      }
    }
    final inflight = (_inFlight[deviceId] ?? 1) - 1;
    if (inflight <= 0) {
      _inFlight.remove(deviceId);
    } else {
      _inFlight[deviceId] = inflight;
    }
    if (_inFlightTotal > 0) _inFlightTotal--;
    if (actualBytes != null) {
      final u = used(deviceId);
      final actual = actualBytes < 0 ? 0 : actualBytes;
      _used[deviceId] = (day: day, bytes: u.bytes + actual, files: u.files + 1);
      if (_used.length > 10000) _used.removeWhere((_, v) => v.day != day);
    }
  }

  void charge(String deviceId, int bytes) {
    final u = used(deviceId);
    _used[deviceId] = (day: _day(), bytes: u.bytes + bytes, files: u.files + 1);
    if (_used.length > 10000) _used.removeWhere((_, v) => v.day != _day());
  }
}

/// One in-flight upload reservation: [commit] with actual bytes or [release]
/// on failure/abort. Settling twice is a no-op.
class UploadReservation {
  UploadReservation._(this._quota, this.deviceId, this.reservedBytes);
  final UploadQuota _quota;
  final String deviceId;
  final int reservedBytes;
  bool _settled = false;

  bool get settled => _settled;

  void commit(int actualBytes) {
    if (_settled) return;
    _settled = true;
    _quota._settle(deviceId, reservedBytes, actualBytes: actualBytes);
  }

  void release() {
    if (_settled) return;
    _settled = true;
    _quota._settle(deviceId, reservedBytes);
  }
}
