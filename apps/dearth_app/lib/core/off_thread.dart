import 'dart:async';

import 'package:flutter/foundation.dart';

/// JSON longer than this is decoded in another isolate. A weather report of
/// 9 KB took 0.55 ms on a desktop, and a wall display is some ten times
/// slower: about here one passes the 4 ms the UI isolate may take (SPEC §12.7).
const int kDecodeHereMax = 8 * 1024;

/// [decode]s [source]: at once when it is short, else in an isolate of its
/// own. The web has none to give, so there it always runs here. [decode] must
/// be a static or top-level function.
FutureOr<T> decodeOffThread<T>(T Function(String) decode, String source) =>
    kIsWeb || source.length <= kDecodeHereMax ? decode(source) : compute(decode, source, debugLabel: 'decode');
