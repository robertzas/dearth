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

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

/// How heavy the frames of opening Calendar, paging a week and opening Month
/// are (ROADMAP PERF-6), compiled ahead of time as on a display: a desktop
/// builds them about ten times faster than the kitchen frame did, in the same
/// proportions. `tool/calendar_probe.sh` builds, runs and compares it.
void main() {
  RealFramesBinding();
  IntegrationTestWidgetsFlutterBinding.ensureInitialized().framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmarkLive;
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
    final got = <FrameTiming>[];
    SchedulerBinding.instance.addTimingsCallback(got.addAll);
    final res = <String, List<List<double>>>{};
    Future<void> step(String name, void Function() act, {bool keep = true}) async {
      got.clear();
      act();
      await _wait(1700); // timings arrive in batches, up to a second late
      final b = [for (final f in got) f.buildDuration.inMicroseconds / 1000];
      if (keep) (res[name] ??= []).add(b);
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
      await step('page', () => cal.step(CalView.week, 1), keep: k);
      await step('page', () => cal.step(CalView.week, -1), keep: k);
      await step('month', () => cal.setView(CalView.month), keep: k);
      if (r == 0) census('month');
      await step('week', () => cal.setView(CalView.week), keep: k);
    }
    // One line a step: each round's heaviest frame build, in ms.
    for (final e in res.entries) {
      debugPrint('PROBE ${e.key}: ${[for (final b in e.value) b.fold(0.0, math.max).toStringAsFixed(1)].join(' ')}');
    }
    debugPrint('PROBE_DONE');
    exit(0);
  });
}
