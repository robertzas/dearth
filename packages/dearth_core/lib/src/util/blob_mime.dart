/// MIME types a browser or app may render inline (SEC-5): images plus audio
/// used by voice clips and routine recordings. SVG and HTML can carry script
/// and must never appear here; anything else is treated as an opaque download.
const Set<String> kInlineBlobMimes = {
  'image/jpeg',
  'image/png',
  'image/webp',
  'image/gif',
  'image/heic',
  'image/avif',
  'audio/mpeg',
  'audio/mp4',
  'audio/aac',
  'audio/ogg',
  'audio/flac',
  'audio/wav',
};

/// The normalized inline MIME for [mime], or `application/octet-stream` for
/// anything outside [kInlineBlobMimes] (including malformed/absent values).
String safeBlobMime(String? mime) {
  final base = (mime ?? '').toLowerCase().split(';').first.trim();
  return kInlineBlobMimes.contains(base) ? base : 'application/octet-stream';
}
