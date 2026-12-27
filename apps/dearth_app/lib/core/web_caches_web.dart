import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Deletes every Cache Storage entry (the PWA precache and any older caches)
/// so a display that leaves a household does not keep its service-worker data
/// (SEC-9, OPS-1). Best effort: a browser without Cache Storage has none.
Future<void> clearWebCaches() async {
  try {
    final keys = await web.window.caches.keys().toDart;
    for (final key in keys.toDart) {
      await web.window.caches.delete(key.toDart).toDart;
    }
  } on Object {
    // Unlink already erased the session and local database; cache cleanup is
    // an extra boundary and must not fail the wipe.
  }
}
