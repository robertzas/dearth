import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:math' as math;

import 'package:dearth_app/app/app.dart';
import 'package:dearth_app/app/display_state.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/env.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/features/calendar/calendar_screen.dart';
import 'package:dearth_app/features/calendar/calendar_state.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:drift/native.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

final _clock = DynamicLibrary.process().lookupFunction<Int32 Function(Int32, Pointer<Int64>), int Function(int, Pointer<Int64>)>('clock_gettime');
final Pointer<Int64> _spec = DynamicLibrary.process().lookupFunction<Pointer<Int64> Function(UintPtr), Pointer<Int64> Function(int)>('malloc')(16);

/// What this thread has computed so far, in ms. Not the time on the wall: a
/// compile running beside the probe moved that by more than any change did.
double _cpu() {
  _clock(3, _spec); // CLOCK_THREAD_CPUTIME_ID: seconds, nanoseconds
  return _spec[0] * 1e3 + _spec[1] / 1e6;
}

/// Times each frame's build, layout and paint.
class _ProbeBinding extends RealFramesBinding {
  final frames = <double>[];
  double _begun = 0;

  @override
  void handleBeginFrame(Duration? rawTimeStamp) {
    _begun = _cpu();
    super.handleBeginFrame(rawTimeStamp);
  }

  @override
  void handleDrawFrame() {
    super.handleDrawFrame();
    frames.add(_cpu() - _begun);
  }
}

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

/// How heavy the frames of opening Calendar, paging a week and opening Month
/// are (docs/performance.md), compiled ahead of time as on a display: a desktop
/// builds them about ten times faster than the kitchen frame did, in the same
/// proportions. `tool/calendar_probe.sh` builds, runs and compares it.
void main() {
  final frames = _ProbeBinding().frames;
  IntegrationTestWidgetsFlutterBinding.ensureInitialized().framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;
  // Reached only when it failed: else the script waits for its time limit.
  tearDownAll(() async {
    await _wait(500); // the reason is still being printed
    exit(1);
  });
  testWidgets('calendar probe', timeout: const Timeout(Duration(minutes: 5)), (tester) async {
    ensureTimeZones();
    // The script sizes the window; an app started before that measures another layout.
    final view = tester.binding.platformDispatcher.views.first;
    for (var i = 0; view.physicalSize != const Size(1777, 1000); i++) {
      if (i == 150) fail('the window is ${view.physicalSize}, not 1777×1000');
      await _wait(100);
    }
    final now = DateTime.now();
    final db = DearthDb(NativeDatabase.memory());
    final c = ProviderContainer(overrides: [
      envProvider.overrideWithValue(AppEnv(fakeNow: DateTime(now.year, now.month, now.day, 10))),
      dbProvider.overrideWithValue(db),
      sessionStoreProvider.overrideWith((ref) => SessionStore(ref.watch(dbProvider), secure: false)),
      nodeIdProvider.overrideWithValue('dprobe'),
      perfTierProvider.overrideWithValue(PerfTier.t1),
    ]);
    await tester.pumpWidget(UncontrolledProviderScope(container: c, child: const DearthApp()));
    await c.read(sessionProvider.notifier).startDemo();
    await _wait(3000);
    await seedPerfEvents(c, 300);
    final today = c.read(todayProvider);
    final router = c.read(routerProvider);
    final cal = c.read(calNavProvider.notifier);
    final res = <String, List<List<double>>>{};
    // Every step paints its pictures anew, as for a week not seen before, unless
    // [seen]: coming back finds them (DStillPaint.shareKey).
    Future<void> step(String name, void Function() act, {bool keep = true, bool seen = false}) async {
      if (!seen) DStillPaint.clearShared();
      frames.clear();
      act();
      // Until the app wants no more frames. Never a fixed time: the software
      // renderer can hold one back for seconds, and the next step would cut in.
      for (var i = 0, still = 0; i < 100 && still < 3; i++) {
        await _wait(100);
        still = frames.isNotEmpty && !SchedulerBinding.instance.hasScheduledFrame ? still + 1 : 0;
      }
      // The first round is slower, and isn't counted.
      if (keep) (res[name] ??= []).add([...frames]);
    }

    void census(String what) {
      final n = <String, int>{};
      var all = 0;
      void visit(Element e) {
        all++;
        n.update('${e.widget.runtimeType}', (v) => v + 1, ifAbsent: () => 1);
        e.visitChildren(visit);
      }

      (find.byType(CalendarScreen).evaluate().first).visitChildren(visit);
      final top = n.entries.toList()..sort((a, b) => b.value - a.value);
      debugPrint('PROBE widgets in $what: $all (${[for (final e in top.take(34)) '${e.key} ${e.value}'].join(', ')})');
    }

    const rounds = int.fromEnvironment('ROUNDS', defaultValue: 4);
    for (var r = 0; r < rounds; r++) {
      final k = r > 0;
      cal.show(today, view: CalView.week);
      await step('home', () => router.go('/'), keep: k);
      await step('open', () => router.go('/calendar'), keep: k);
      if (r == 0) census('week');
      router.go('/');
      await _wait(300);
      await step('back', () => router.go('/calendar'), keep: k, seen: true);
      await step('page', () => cal.step(CalView.week, 1), keep: k);
      await step('page', () => cal.step(CalView.week, -1), keep: k);
      await step('month', () => cal.setView(CalView.month), keep: k);
      if (r == 0) census('month');
      await step('week', () => cal.setView(CalView.week), keep: k);
    }
    // One line a step: each round's heaviest frame, in ms.
    for (final e in res.entries) {
      debugPrint('PROBE ${e.key}: ${[for (final b in e.value) b.fold(0.0, math.max).toStringAsFixed(1)].join(' ')}');
    }
    // And all its frames together, so work that only moved or grew shows.
    for (final e in res.entries) {
      debugPrint('PROBE ${e.key}_all: ${[for (final b in e.value) b.fold(0.0, (a, x) => a + x).toStringAsFixed(1)].join(' ')}');
    }
    for (final e in res.entries) {
      debugPrint('PROBE frames of ${e.key}: ${[for (final ms in e.value.last.take(24)) ms.toStringAsFixed(1)].join(' ')}');
    }
    debugPrint('PROBE_DONE');
    exit(0);
  });
}
