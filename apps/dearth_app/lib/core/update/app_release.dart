import 'package:dearth_core/dearth_core.dart';
import 'package:flutter/foundation.dart';

export 'package:dearth_core/dearth_core.dart' show AppVersion, kReleaseRepo;

/// A published release's APK for one ABI.
@immutable
class AppRelease {
  const AppRelease({required this.tag, required this.version, required this.apkUrl, required this.size, this.sha256, this.publishedAt});

  /// `v0.1.97`.
  final String tag;
  final AppVersion version;
  final Uri apkUrl;
  final int size;

  /// The asset's SHA-256 as GitHub reports it (hex), when it does.
  final String? sha256;
  final DateTime? publishedAt;

  /// A release from GitHub's releases API, with the APK built for [abi]
  /// (`dearth-<version>-android-<abi>.apk`), or null when it has none, isn't
  /// a release version, or is a draft or a pre-release.
  static AppRelease? fromGitHub(Map<String, Object?> json, String abi) {
    final tag = json['tag_name'];
    if (tag is! String || json['draft'] == true || json['prerelease'] == true) return null;
    final version = AppVersion.tryParse(tag);
    if (version == null) return null;
    final assets = json['assets'] is List<Object?> ? json['assets']! as List<Object?> : const <Object?>[];
    for (final a in assets.whereType<Map<String, Object?>>()) {
      final name = a['name'];
      final url = a['browser_download_url'];
      if (name is! String || url is! String || !name.endsWith('-android-$abi.apk')) continue;
      final digest = a['digest'];
      return AppRelease(
        tag: tag,
        version: version,
        apkUrl: Uri.parse(url),
        size: (a['size'] as num?)?.toInt() ?? 0,
        sha256: digest is String && digest.startsWith('sha256:') ? digest.substring(7).toLowerCase() : null,
        publishedAt: DateTime.tryParse('${json['published_at'] ?? ''}'),
      );
    }
    return null;
  }

  @override
  bool operator ==(Object other) => other is AppRelease && other.tag == tag && other.apkUrl == apkUrl && other.sha256 == sha256;

  @override
  int get hashCode => Object.hash(tag, apkUrl, sha256);
}

/// From GitHub's releases list: the newest release with an APK for [abi].
/// Every published release passed CI's gate, E2E and web perf check, so
/// every display takes the newest, installing by itself or not (SPEC §15.3).
AppRelease? newestRelease(List<Object?> releases, String abi) {
  AppRelease? newest;
  for (final r in releases.whereType<Map<String, Object?>>().map((j) => AppRelease.fromGitHub(j, abi)).nonNulls) {
    if (newest == null || r.version > newest.version) newest = r;
  }
  return newest;
}

/// When a display installs a new release by itself (SPEC §15.3).
abstract final class UpdateMode {
  /// Only when a grown-up taps Install (the default).
  static const manual = 'manual';

  /// During the night hours, while the night clock or the photo frame is up.
  static const nightly = 'nightly';

  /// As soon as nobody is using it: the photo frame, the night clock, or
  /// the screen off.
  static const idle = 'idle';
}

/// Whether an automatic install may start now. Never while someone uses
/// the display ([idle] is false), in Privacy mode ([privacy]: its frame is
/// private and a restart would drop back to the normal household UI), or
/// while a kitchen timer counts down: the app restarts to update, and a
/// timer's alarm must not be lost. Nightly waits for the household's night
/// hours ([nightTime]); with no night schedule, 2–5 am household time
/// ([minuteOfDay]).
bool mayAutoInstall({required String mode, required bool idle, required bool timerRunning, required bool? nightTime, required int minuteOfDay, bool privacy = false}) {
  if (!idle || timerRunning || privacy) return false;
  return switch (mode) {
    UpdateMode.idle => true,
    UpdateMode.nightly => nightTime ?? (minuteOfDay >= 2 * 60 && minuteOfDay < 5 * 60),
    _ => false,
  };
}
