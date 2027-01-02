import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Deletes this app's own Cache Storage entries (the PWA precache and any
/// older `dearth-*` caches) so a display that leaves a household does not keep
/// its service-worker data (SEC-9, OPS-1). Other apps' caches on a shared
/// origin stay untouched. Best effort: a browser without Cache Storage has
/// none, and one failed delete does not stop the rest.
Future<void> clearWebCaches() async {
  try {
    final keys = await web.window.caches.keys().toDart;
    for (final key in keys.toDart) {
      final name = key.toDart;
      if (!name.startsWith('dearth-')) continue;
      try {
        await web.window.caches.delete(name).toDart;
      } on Object {
        // Try the remaining caches.
      }
    }
  } on Object {
    // Unlink already erased the session and local database; cache cleanup is
    // an extra boundary and must not fail the wipe.
  }
}
