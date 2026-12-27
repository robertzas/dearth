import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// Kid-room/custom displays are pinned to the Toybox (SPEC §9.2); only the
/// Toybox and the PIN-gated Settings route are reachable (SEC-2/SEC-3).
void main() {
  for (final role in [DeviceRole.kidRoom, DeviceRole.custom]) {
    testWidgets('SEC-2/SEC-3: a $role Hub display redirects direct routes to the Toybox', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await AppHarness.boot(tester, overrides: [
        initialSessionProvider.overrideWithValue(
          Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: 't', role: role, deviceName: 'Kid display'),
        ),
        syncClientProvider.overrideWithValue(null),
        hubApiProvider.overrideWithValue(null),
      ]);
      await h.settle();
      final router = h.container.read(routerProvider);
      String location() => router.routerDelegate.currentConfiguration.uri.path;
      expect(location(), '/toybox');
      expect(byId('screen.toybox'), findsOneWidget);

      for (final place in ['/', '/photos', '/calendar', '/weather', '/lists', '/meals', '/kids']) {
        router.go(place);
        await h.settle(5);
        expect(location(), '/toybox', reason: '$role direct route $place');
        expect(byId('screen.toybox'), findsOneWidget, reason: place);
      }

      // Settings stays reachable from the grown-up corner, but the screen
      // itself asks for a grown-up PIN before showing anything.
      router.go('/settings/toybox');
      await h.settle(10);
      expect(location(), '/settings/toybox');
      expect(byId('screen.settings.locked'), findsOneWidget);
      await h.shutdown();
      handle.dispose();
    });
  }

  testWidgets('SEC-15: a demotion to kid_room redirects an open direct route to the Toybox', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.boot(tester, overrides: [
      initialSessionProvider.overrideWithValue(
        const Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: 't', deviceName: 'Kitchen'),
      ),
      syncClientProvider.overrideWithValue(null),
      hubApiProvider.overrideWithValue(null),
    ]);
    await h.settle();
    final router = h.container.read(routerProvider);
    router.go('/photos');
    await h.settle();
    expect(router.routerDelegate.currentConfiguration.uri.path, '/photos');

    await h.container.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd1', role: DeviceRole.kidRoom, admin: false);
    await h.settle();
    expect(router.routerDelegate.currentConfiguration.uri.path, '/toybox');
    expect(byId('screen.toybox'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });
}
