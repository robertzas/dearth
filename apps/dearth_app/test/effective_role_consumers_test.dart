import 'package:dearth_app/app/app.dart';
import 'package:dearth_app/app/destinations.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/app/toddler.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/features/kids/kids_data.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

import 'support/app_harness.dart';

final _telemetryProvider = Provider<Map<String, Object?> Function()>(appTelemetry);

class _RecordingWakelock extends WakelockPlusPlatformInterface {
  final calls = <bool>[];

  @override
  Future<void> toggle({required bool enable}) async {
    calls.add(enable);
  }

  @override
  Future<bool> get enabled async => calls.isNotEmpty && calls.last;
}

/// SEC-15: consumers outside Settings/router must follow the effective role
/// too, never a stale synced `devices` row that lags a Hub role change.
void main() {
  Future<AppHarness> bootDisplay(
    WidgetTester tester, {
    required String sessionRole,
    required String rowRole,
    bool tapStorm = false,
  }) async {
    final h = await AppHarness.boot(
      tester,
      overrides: [
        initialSessionProvider.overrideWithValue(
          Session(mode: SessionMode.hub, hubUrl: 'http://hub.test', deviceId: 'd-display', token: 't', role: sessionRole, deviceName: 'Display'),
        ),
        hubApiProvider.overrideWithValue(null),
        syncClientProvider.overrideWithValue(null),
        if (tapStorm) tapStormEnabledProvider.overrideWithValue(true),
      ],
    );
    final seed = Mutator(store: SyncStore(h.db), clock: HlcClock('seed'), sink: (_) async {});
    await tester.runAsync(() => seed.commit([
          seed.makeOp('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'color': 0, 'emoji': '👩', 'sort_key': 'a'}),
          seed.makeOp('devices', 'd-display', {'name': 'Display', 'role': rowRole}),
        ]));
    await h.settle(30);
    return h;
  }

  testWidgets('SEC-15: a demoted kid-room over a stale kitchen row treats Settings as a kid surface', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await bootDisplay(tester, sessionRole: DeviceRole.kidRoom, rowRole: DeviceRole.kitchen, tapStorm: true);
    final router = h.container.read(routerProvider);
    router.go('/settings');
    await h.settle();
    expect(router.routerDelegate.currentConfiguration.uri.path, '/settings');
    expect(h.container.read(effectiveRoleProvider), DeviceRole.kidRoom);
    for (var i = 0; i < 6; i++) {
      await tester.tapAt(const Offset(20, 20));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await h.settle();
    expect(byId('littlehands'), findsNothing, reason: 'a kid-room display is a kid surface even while its stale row says kitchen');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SEC-15: wake lock stays on for a kitchen session over a stale personal row', (tester) async {
    final previous = wakelockPlusPlatformInstance;
    final wakelock = _RecordingWakelock();
    wakelockPlusPlatformInstance = wakelock;
    addTearDown(() => wakelockPlusPlatformInstance = previous);
    final handle = tester.ensureSemantics();
    final h = await bootDisplay(tester, sessionRole: DeviceRole.kitchen, rowRole: DeviceRole.personal);
    final settings = h.container.read(deviceSettingsProvider);
    expect(settings.role, DeviceRole.personal, reason: 'the raw synced row role stays available to write checks');
    expect(settings.effectiveRole, DeviceRole.kitchen);
    expect(settings.isPersonal, isFalse, reason: 'isPersonal follows the effective role, not the stale row');
    expect(wakelock.calls, isNotEmpty);
    expect(wakelock.calls.last, isTrue, reason: 'only the effective role being Personal suppresses wake lock');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SEC-15: wake lock follows a role change over a stale row', (tester) async {
    final previous = wakelockPlusPlatformInstance;
    final wakelock = _RecordingWakelock();
    wakelockPlusPlatformInstance = wakelock;
    addTearDown(() => wakelockPlusPlatformInstance = previous);
    final handle = tester.ensureSemantics();
    final h = await bootDisplay(tester, sessionRole: DeviceRole.personal, rowRole: DeviceRole.kitchen);
    expect(h.container.read(deviceSettingsProvider).isPersonal, isTrue);
    expect(wakelock.calls.last, isFalse, reason: 'effective Personal suppresses wake lock over a stale kitchen row');
    await tester.runAsync(() => h.container.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd-display', role: DeviceRole.kitchen, admin: false));
    await h.settle();
    expect(wakelock.calls.last, isTrue, reason: 'promotion to kitchen re-enables wake lock even while the row stays stale');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SEC-15: telemetry reports the effective role, not a stale devices row', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await bootDisplay(tester, sessionRole: DeviceRole.kitchen, rowRole: DeviceRole.personal);
    final telemetry = h.container.read(_telemetryProvider);
    expect(telemetry()['role'], DeviceRole.kitchen, reason: 'stale personal row must not be reported to the Hub');
    await tester.runAsync(() => h.container.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd-display', role: DeviceRole.kidRoom, admin: false));
    await h.settle();
    expect(telemetry()['role'], DeviceRole.kidRoom);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SEC-15: canMakeBoards follows the effective role across a stale row and a promotion', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await bootDisplay(tester, sessionRole: DeviceRole.kidRoom, rowRole: DeviceRole.kitchen);
    expect(h.container.read(canMakeBoardsProvider), isFalse, reason: 'demoted kid-room cannot put routines up even with a stale kitchen row');
    await tester.runAsync(() => h.container.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd-display', role: DeviceRole.kitchen, admin: false));
    await h.settle();
    expect(h.container.read(canMakeBoardsProvider), isTrue, reason: 'promoted kitchen can put routines up even with a stale row');
    await h.shutdown();
    handle.dispose();
  });
}
