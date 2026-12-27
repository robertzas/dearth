import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'app_release.dart';

/// Downloads a release APK to a temporary directory and verifies it against
/// the release's published SHA-256 and byte size. Fails closed when GitHub
/// omitted the digest, when the stream is truncated, or when the checksum
/// differs (CI-5). The file is written as `.part` and renamed only after it
/// verifies, so a crash or failed download never leaves a good-looking APK.
class UpdateDownloader {
  UpdateDownloader({
    required this.client,
    required this.directory,
    this.connectTimeout = const Duration(seconds: 30),
    this.idleTimeout = const Duration(seconds: 60),
  });

  final http.Client client;

  /// Base directory for the update cache (temporary directory on device).
  final Future<Directory> Function() directory;
  final Duration connectTimeout;
  final Duration idleTimeout;

  Future<Directory> _updatesDir() async {
    final dir = Directory(p.join((await directory()).path, 'updates'));
    await dir.create(recursive: true);
    return dir;
  }

  /// The verified APK file for [r].
  Future<File> download(AppRelease r, {void Function(double progress)? onProgress}) async {
    final expected = r.sha256?.toLowerCase();
    if (expected == null || expected.isEmpty) {
      throw const FormatException('this release has no published SHA-256 checksum');
    }
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expected)) {
      throw const FormatException('this release has a malformed SHA-256 checksum');
    }
    final dir = await _updatesDir();
    final file = File(p.join(dir.path, 'dearth-${r.version}.apk'));
    final part = File('${file.path}.part');
    // Remove older cache files and any stale partial attempt.
    await for (final f in dir.list()) {
      if (f.path != file.path && f.path != part.path) await f.delete(recursive: true);
    }
    if (part.existsSync()) await part.delete();

    http.StreamedResponse res;
    try {
      res = await client.send(http.Request('GET', r.apkUrl)).timeout(connectTimeout);
    } on TimeoutException {
      throw TimeoutException('the download did not start in time');
    }
    if (res.statusCode != 200) {
      await res.stream.drain<void>().catchError((Object _) {});
      throw HttpException('GitHub answered ${res.statusCode}');
    }
    final declared = res.contentLength;
    final total = r.size > 0 ? r.size : (declared ?? 0);
    final digest = _DigestSink();
    final hash = sha256.startChunkedConversion(digest);
    final out = part.openWrite();
    var got = 0;
    try {
      await for (final chunk in res.stream.timeout(idleTimeout)) {
        got += chunk.length;
        if (r.size > 0 && got > r.size) {
          throw const FormatException('the download is larger than the published APK');
        }
        out.add(chunk);
        hash.add(chunk);
        if (total > 0) onProgress?.call(got / total);
      }
      await out.close();
      hash.close();
      if (declared != null && declared >= 0 && got != declared) {
        throw const FormatException('the download stopped early');
      }
      if (r.size > 0 && got != r.size) {
        throw const FormatException('the download size does not match the published APK');
      }
      if ('${digest.value}' != expected) {
        throw const FormatException('the APK doesn’t match its published checksum');
      }
      if (file.existsSync()) await file.delete();
      return await part.rename(file.path);
    } on Object {
      try {
        await out.close();
      } on Object {
        // The failure is already being reported.
      }
      if (part.existsSync()) await part.delete();
      rethrow;
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// Persists one update install attempt and the versions that failed to
/// install, so a crash-looping APK is not retried by itself after a restart.
class UpdateAttemptStore {
  UpdateAttemptStore(this.file);
  final Future<File> Function() file;

  Future<({AppVersion? attempt, Set<AppVersion> failed})> load() async {
    try {
      final f = await file();
      if (!f.existsSync()) return (attempt: null, failed: <AppVersion>{});
      final map = jsonDecode(await f.readAsString());
      if (map is! Map<String, Object?>) return (attempt: null, failed: <AppVersion>{});
      return (
        attempt: AppVersion.tryParse('${map['attempt'] ?? ''}'),
        failed: {for (final v in (map['failed'] as List<Object?>?) ?? const []) ?AppVersion.tryParse('$v')},
      );
    } on Object {
      return (attempt: null, failed: <AppVersion>{});
    }
  }

  Future<void> save({AppVersion? attempt, required Set<AppVersion> failed}) async {
    await (await file()).writeAsString(jsonEncode({'attempt': ?attempt?.toString(), 'failed': [for (final v in failed) '$v']}));
  }

  /// Settles an interrupted attempt after start: [current] running means the
  /// install succeeded; anything older means it failed. Returns the version
  /// that failed (now persisted) and whether an upgrade was confirmed.
  Future<({AppVersion? failedVersion, bool upgraded, Set<AppVersion> failed})> settle(AppVersion? current, Set<AppVersion> failed) async {
    final saved = await load();
    failed.addAll(saved.failed);
    final attempt = saved.attempt;
    if (attempt == null) return (failedVersion: null, upgraded: false, failed: failed);
    if (current != null && current >= attempt) {
      await save(failed: failed);
      return (failedVersion: null, upgraded: true, failed: failed);
    }
    failed.add(attempt);
    await save(failed: failed);
    return (failedVersion: attempt, upgraded: false, failed: failed);
  }
}
