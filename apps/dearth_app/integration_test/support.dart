import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show DemoIds;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// Frames only when the app asks for them, as on a real display.
///
/// Every live test policy but `benchmark` makes the binding ask the engine
/// for another frame at the end of each one, so a still screen redraws at
/// the display's full rate (Home "idle" measured 41 fps and 26 % CPU; the
/// app itself, 0 %). `benchmark` stops that but drops the app's own
/// requests too, so animations stall. Here the binding runs each frame's
/// draw phase under `benchmark` (no trailing request) and passes on any
/// frame the app asked for meanwhile, once the draw is over.
class RealFramesBinding extends IntegrationTestWidgetsFlutterBinding {
  bool _drawing = false;
  bool _wanted = false;

  @override
  void scheduleFrame() {
    if (_drawing) {
      _wanted = true;
      return;
    }
    super.scheduleFrame();
  }

  @override
  void handleDrawFrame() {
    _drawing = true;
    framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmark;
    try {
      super.handleDrawFrame();
    } finally {
      framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;
      _drawing = false;
    }
    if (_wanted) {
      _wanted = false;
      scheduleFrame();
    }
  }
}

/// 300 timed events over five weeks around today: 60 a week (SPEC §12.9).
Future<void> seedPerfEvents(ProviderContainer c, int count) async {
  final time = c.read(householdTimeProvider);
  final w = c.read(writerProvider);
  final today = time.today();
  const titles = ['Swim lesson', 'Dentist', 'Soccer practice', 'Piano', 'Playdate', 'Groceries', 'Library', 'Vet', 'Book club', 'Haircut'];
  await w.commit([
    for (var i = 0; i < count; i++)
      w.op('events', 'perf-$i', {
        'source_id': Ids.familyCalendar,
        'title': titles[i % titles.length],
        'start_ms': time.msAt(today.addDays(i % 35 - 14), 7 + i % 12, (i * 15) % 60),
        'end_ms': time.msAt(today.addDays(i % 35 - 14), 7 + i % 12, (i * 15) % 60) + 45 * 60000,
        'tz': time.zoneName,
        'profile_ids': [if (i.isEven) DemoIds.mom, if (i % 3 == 0) DemoIds.ava],
      }),
  ]);
}
