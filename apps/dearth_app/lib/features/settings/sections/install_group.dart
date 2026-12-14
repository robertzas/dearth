import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/platform/install.dart';
import '../../../core/providers.dart';
import '../settings_screen.dart';

/// How this browser installs Dearth, kept current as the browser offers
/// its prompt or reports the app installed.
final installWayProvider = StreamProvider.autoDispose<InstallWay>((ref) async* {
  yield currentInstallWay();
  await for (final _ in installChanges()) {
    yield currentInstallWay();
  }
});

/// What to call the row and how to install, per browser (SPEC FR-CMP-01).
(String, String)? _how(InstallWay way) => switch (way) {
  InstallWay.none => null,
  InstallWay.prompt => ('Install Dearth', 'Its own window and an icon with your other apps, opening straight to the family’s day'),
  InstallWay.installed => ('Installed', 'Open Dearth from your apps, the dock or the home screen'),
  InstallWay.chrome => (
    'Install Dearth',
    'Click the install icon at the right of the address bar, or open Chrome’s ⋮ menu → Cast, save, and share → Install page as app. Already installed? The address bar offers to open it.',
  ),
  InstallWay.chromeAndroid => ('Install Dearth', 'Open Chrome’s ⋮ menu → Add to Home screen → Install. Phones and tablets can also run the Android app.'),
  InstallWay.edge => ('Install Dearth', 'Click the install icon in the address bar, or open Edge’s ⋯ menu → Apps → Install this site as an app.'),
  InstallWay.insecure => (
    'Install needs an https:// address',
    'Browsers install apps only from secure addresses, and this one starts with http://. Open Dearth at the Hub’s HTTPS address (a reverse proxy or tunnel in front of the Hub) to install it. Chrome’s ⋮ menu → Cast, save, and share can still put a shortcut on the desktop.',
  ),
  InstallWay.safariMac => ('Add Dearth to the Dock', 'In Safari’s menu bar: File → Add to Dock. It opens in its own window, like any other app.'),
  InstallWay.ios => ('Add Dearth to the Home Screen', 'Tap the Share button, then Add to Home Screen. It opens full screen, like any other app.'),
  InstallWay.firefox => ('Install Dearth', 'Firefox doesn’t install web apps on computers. Open this page in Chrome, Edge or Safari to install it.'),
  InstallWay.firefoxAndroid => ('Install Dearth', 'Open Firefox’s ⋮ menu → Add app to Home screen.'),
  InstallWay.other => ('Install Dearth', 'Look in your browser’s menu for Install or Add to Home screen.'),
};

/// "Install Dearth" for the web app (SPEC FR-CMP-01): the browser's own
/// install dialog where it hands one over, the steps where it doesn't, and
/// nothing once Dearth runs as the installed app.
class InstallGroup extends ConsumerWidget {
  const InstallGroup({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final way = ref.watch(installWayProvider).value ?? InstallWay.none;
    final how = _how(way);
    if (how == null) return const SizedBox.shrink();
    final (title, subtitle) = how;
    return SettingsGroup(
      title: 'App',
      children: [
        DListRow(
          id: 'device.install',
          title: title,
          subtitle: subtitle,
          leading: Icon(
            way == InstallWay.installed ? Icons.check_circle_rounded : (t.isPhone ? Icons.install_mobile_rounded : Icons.install_desktop_rounded),
            color: way == InstallWay.installed ? t.colors.success : t.colors.inkSecondary,
          ),
          trailing: way == InstallWay.prompt
              ? DButton(
                  label: 'Install',
                  id: 'device.install.go',
                  size: DButtonSize.sm,
                  onPressed: () async {
                    if (await promptInstall()) ref.read(toastProvider).show('Dearth is installed. Find it with your apps.', emoji: '✅', tone: DBannerTone.success);
                  },
                )
              : null,
        ),
      ],
    );
  }
}
