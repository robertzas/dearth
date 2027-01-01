import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../sync/hub_api.dart';

/// Largest single picture carried between Hubs (matches the Hub upload cap).
const int kMaxMoveBlobBytes = 50 * 1024 * 1024;

/// Reports a move's progress: what is happening, and how far along (0–1)
/// when that is known.
typedef MoveProgress = void Function(String step, double? fraction);

/// Copies a household from one Hub to another (SPEC §7.2, §8.7): the
/// pictures its rows point at first, so nothing shows broken, then every
/// row. Both Hubs need admin access ([HubApi.adminPassword] or an admin
/// device token). The household that moves takes over where both Hubs have
/// the same row; the source keeps its copy.
Future<void> moveHousehold(HubApi from, HubApi to, {MoveProgress? onProgress}) async {
  onProgress?.call('Reading the family’s data…', null);
  final export = await from.exportHousehold();
  final blobs = [
    for (final b in export['blobs'] as List? ?? const [])
      if (b is Map<String, Object?> && b['sha'] is String) b,
  ];
  if (blobs.isNotEmpty) {
    final missing = (await to.missingBlobs([for (final b in blobs) b['sha']! as String])).toSet();
    final todo = [for (final b in blobs) if (missing.contains(b['sha'])) b];
    var done = 0;
    // A few at a time: photo albums run to hundreds of files.
    final queue = todo.iterator;
    Future<void> worker() async {
      while (queue.moveNext()) {
        final b = queue.current;
        final sha = b['sha']! as String;
        if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(sha)) throw const FormatException('The source Hub returned a bad picture reference');
        final Uint8List bytes;
        try {
          bytes = await from.blobBytes(sha);
        } on HubApiException catch (e) {
          if (e.code != 'blob_missing') rethrow;
          throw StateError('A picture the household needs is missing from the source Hub');
        }
        if (bytes.length > kMaxMoveBlobBytes) throw const FormatException('A picture is too large to move');
        if (crypto.sha256.convert(bytes).toString() != sha) throw const FormatException('A picture from the source Hub is damaged');
        await to.putBlob(sha, bytes, mime: safeBlobMime(b['mime'] as String?), origin: b['origin'] as String?);
        done++;
        onProgress?.call('Copying photos and pictures…', done / todo.length);
      }
    }

    if (todo.isNotEmpty) {
      onProgress?.call('Copying photos and pictures…', 0);
      await Future.wait([for (var i = 0; i < 3; i++) worker()]);
    }
    // Every referenced picture must be on the destination before rows point
    // at it (OPS-2): a move must not leave a household with broken pictures.
    final stillMissing = await to.missingBlobs([for (final b in blobs) b['sha']! as String]);
    if (stillMissing.isNotEmpty) throw StateError('The Hub is missing ${stillMissing.length} picture(s) after copying');
  }
  onProgress?.call('Copying the family’s data…', null);
  await to.importHousehold(export);
}
