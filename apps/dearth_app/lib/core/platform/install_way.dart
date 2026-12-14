/// How this browser installs Dearth as an app of its own (SPEC FR-CMP-01):
/// a window and an icon on the desktop, the dock or the home screen.
enum InstallWay {
  /// Not a browser, or already running as the installed app.
  none,

  /// The browser handed over its install prompt (Chromium): one tap installs.
  prompt,

  /// Installed from this tab a moment ago.
  installed,

  /// Chrome and other Chromium browsers on a computer, with no prompt: not
  /// offered yet, or already installed.
  chrome,

  /// Chrome on Android with no prompt.
  chromeAndroid,

  /// Microsoft Edge with no prompt.
  edge,

  /// A Chromium browser on a plain http:// address: browsers install apps
  /// only from secure origins (https://, or localhost).
  insecure,

  /// Safari on a Mac (Sonoma and later): File → Add to Dock.
  safariMac,

  /// iPhone and iPad, in any browser: Share → Add to Home Screen.
  ios,

  /// Firefox on a computer, which doesn't install web apps.
  firefox,

  /// Firefox on Android.
  firefoxAndroid,

  /// Anything else: the browser's own menu, if it can.
  other,
}

/// Picks the way from what the browser says about itself. Pure, so the
/// rules are testable off the web.
InstallWay installWayFor({
  required String userAgent,
  required bool secure,
  required bool standalone,
  required bool canPrompt,
  bool installed = false,
  int maxTouchPoints = 0,
}) {
  final ua = userAgent;
  if (standalone) return InstallWay.none;
  if (installed) return InstallWay.installed;
  if (canPrompt) return InstallWay.prompt;
  // iPadOS asks for desktop pages as a Mac; only its touch screen gives it away.
  if (RegExp('iPhone|iPad|iPod').hasMatch(ua) || (ua.contains('Macintosh') && maxTouchPoints > 1)) return InstallWay.ios;
  final android = ua.contains('Android');
  if (ua.contains('Firefox/')) return android ? InstallWay.firefoxAndroid : InstallWay.firefox;
  final chromium = ua.contains('Chrome/') || ua.contains('Chromium/');
  if (chromium && !secure) return InstallWay.insecure;
  if (ua.contains('Edg/') || ua.contains('EdgA/')) return InstallWay.edge;
  if (chromium) return android ? InstallWay.chromeAndroid : InstallWay.chrome;
  if (ua.contains('Macintosh') && ua.contains('Safari/')) return InstallWay.safariMac;
  return InstallWay.other;
}
