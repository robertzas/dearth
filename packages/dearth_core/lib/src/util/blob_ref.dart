import 'json.dart';

/// The sha a row's blob column points at: a bare sha, or a JSON reference
/// (`{sha, mime, w, h, bytes}`: uploads, face crops).
String? blobSha(String? ref) {
  if (ref == null || ref.isEmpty) return null;
  if (RegExp(r'^[a-f0-9]{64}$').hasMatch(ref)) return ref;
  final sha = decodeJsonMap(ref)['sha'];
  return sha is String ? sha : null;
}
