import 'package:dearth_core/dearth_core.dart';
import 'package:test/test.dart';

/// Shared inline MIME allowlist (SEC-5, SEC-9): images and audio stay inline,
/// script-capable types are always opaque downloads.
void main() {
  test('SEC-5: inline image and audio types are kept normalized', () {
    for (final mime in const [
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
    ]) {
      expect(safeBlobMime(mime), mime, reason: mime);
      expect(safeBlobMime(' ${mime.toUpperCase()}; charset=x'), mime, reason: mime);
    }
  });

  test('SEC-5: HTML, SVG, missing and unknown MIME types become octet-stream', () {
    for (final mime in const [null, '', 'text/html', 'image/svg+xml', 'application/javascript', 'audio/x-unknown']) {
      expect(safeBlobMime(mime), 'application/octet-stream', reason: '$mime');
    }
    expect(kInlineBlobMimes, isNot(contains('text/html')));
    expect(kInlineBlobMimes, isNot(contains('image/svg+xml')));
  });
}
