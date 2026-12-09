import 'package:dearth_app/app/display_state.dart';
import 'package:dearth_app/core/sound.dart';
import 'package:dearth_app/features/doorbell/doorbell.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// The doorbell pop-up (SPEC FR-HA-03): rings arrive from the Hub on the
/// doorbell channel; the Hub's side is in hub/dearth_hub/test/home_assistant_test.dart.
void main() {
  testWidgets('FR-HA-03: a ring wakes the photo frame, chimes once, shows the door and its camera; Dismiss, another display or two minutes close it', (tester) async {
    final sound = RecordingSound();
    final asked = <(String, int)>[];
    final h = await AppHarness.demo(tester, sound: sound, overrides: [
      cameraFrameFetchProvider.overrideWithValue((camera, width) async {
        asked.add((camera, width));
        throw StateError('the camera is offline');
      }),
    ]);
    final c = h.container;
    final doorbell = c.read(doorbellProvider.notifier);
    int chimes() => sound.played.where((p) => p.$1 == Sfx.doorbell).length;

    c.read(displayProvider.notifier).startScreensaver();
    await h.settle(5);
    expect(c.read(displayProvider).mode, DisplayMode.screensaver);

    doorbell.receive({'id': 'r1', 'name': 'Front Door', 'camera': 'camera.front', 'atMs': 0});
    await h.settle(5);
    expect(c.read(displayProvider).mode, DisplayMode.active, reason: 'a ring wakes the display');
    expect(chimes(), 1);
    expect(byId('doorbell.popup'), findsOneWidget);
    expect(labelOf(tester, 'doorbell.title'), 'Front Door');
    expect(find.text('Someone’s at the door'), findsOneWidget);
    expect(asked.first.$1, 'camera.front');
    expect(asked.first.$2, greaterThanOrEqualTo(160), reason: 'asked for at the box’s pixel width');
    expect(find.text('The camera isn’t answering'), findsOneWidget);
    expectNoFallbackText();

    // The same ring again (a reconnect, a repeat) chimes no more.
    doorbell.receive({'id': 'r1', 'name': 'Front Door', 'camera': 'camera.front'});
    await h.settle(2);
    expect(chimes(), 1);

    // Someone answered on another display.
    doorbell.receive({'id': 'r1', 'dismissed': true});
    await h.settle(2);
    expect(byId('doorbell.popup'), findsNothing);

    // A ring with no camera and no name; Dismiss here.
    doorbell.receive({'id': 'r2'});
    await h.settle(5);
    expect(labelOf(tester, 'doorbell.title'), 'Someone’s at the door');
    expect(byId('doorbell.camera'), findsNothing);
    expect(chimes(), 2);
    await tester.tap(byId('doorbell.dismiss'));
    await h.settle(2);
    expect(byId('doorbell.popup'), findsNothing);
    expect(c.read(doorbellProvider), isNull);

    // Nobody came: it closes by itself.
    doorbell.receive({'id': 'r3', 'camera': 'camera.front'});
    await h.settle(2);
    expect(byId('doorbell.popup'), findsOneWidget);
    await tester.pump(DoorbellController.showFor + const Duration(seconds: 1));
    await h.settle(2);
    expect(byId('doorbell.popup'), findsNothing);
    await h.shutdown();
  });

  test('FR-HA-03: a ring needs an id; a blank name or camera reads as none', () {
    expect(DoorbellRing.fromJson(const {'name': 'Front'}), isNull);
    final r = DoorbellRing.fromJson(const {'id': 'x', 'name': '  ', 'camera': ''})!;
    expect(r.name, kSomeoneAtTheDoor);
    expect(r.camera, isNull);
  });
}
