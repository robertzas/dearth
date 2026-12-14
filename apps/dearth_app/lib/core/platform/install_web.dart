import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'install_way.dart';

/// Chromium's `beforeinstallprompt` event, which index.html keeps in
/// `window.dearthInstall`: it fires once, early, often before Flutter runs.
extension type _InstallPrompt._(JSObject _) implements JSObject {
  external JSPromise<JSAny?> prompt();
  external JSPromise<_Choice> get userChoice;
}

extension type _Choice._(JSObject _) implements JSObject {
  external String get outcome;
}

InstallWay currentInstallWay() {
  final w = web.window;
  bool mode(String m) => w.matchMedia('(display-mode: $m)').matches;
  // Safari on iOS marks a home-screen app with navigator.standalone.
  final iosApp = (w.navigator as JSObject)['standalone'].dartify() == true;
  return installWayFor(
    userAgent: w.navigator.userAgent,
    secure: w.isSecureContext,
    standalone: iosApp || mode('standalone') || mode('minimal-ui') || mode('window-controls-overlay'),
    canPrompt: globalContext['dearthInstall'].isDefinedAndNotNull,
    installed: globalContext['dearthInstalled'].dartify() == true,
    maxTouchPoints: w.navigator.maxTouchPoints,
  );
}

final _changes = StreamController<void>.broadcast();
var _listening = false;

/// Fires when the browser offers its prompt or reports the app installed
/// (index.html turns both into a `dearth-install` event).
Stream<void> installChanges() {
  if (!_listening) {
    _listening = true;
    web.window.addEventListener('dearth-install', ((web.Event _) => _changes.add(null)).toJS);
  }
  return _changes.stream;
}

/// Shows the browser's install dialog; true when the family said yes. The
/// event works once: a dismissed prompt comes back on a later visit.
Future<bool> promptInstall() async {
  final kept = globalContext['dearthInstall'];
  if (kept.isUndefinedOrNull) return false;
  globalContext['dearthInstall'] = null;
  try {
    final event = kept! as _InstallPrompt;
    await event.prompt().toDart;
    return (await event.userChoice.toDart).outcome == 'accepted';
  } finally {
    _changes.add(null);
  }
}
