import 'dart:async';

import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/core/env.dart';
import 'package:dearth_app/core/pictures/picture_store.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The first adult action on a screen that never watched grown-up state must
/// wait for the policy read instead of opening a dead-end PIN sheet in a
/// PIN-less household (SPEC §9.3, E2E calendar/kids first taps).
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets('P1: ensureGrownUp as first reader opens directly in a no-PIN household', (tester) async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final seed = Mutator(store: SyncStore(db), clock: HlcClock('seed'), sink: (_) async {});
    await tester.runAsync(() async {
      await seed.commit([
        seed.makeOp('households', Ids.household, {'name': 'Home'}),
        seed.makeOp('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'sort_key': 'a'}),
      ]);
    });
    final now = DateTime(2026, 12, 27, 12);
    final container = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('test'),
      envProvider.overrideWithValue(AppEnv(fakeNow: now)),
      appClockProvider.overrideWithValue(AppClock(startAt: now)),
      initialSessionProvider.overrideWithValue(const Session(mode: SessionMode.demo, admin: true)),
      pictureStoreProvider.overrideWithValue(null),
    ]);
    addTearDown(container.dispose);

    late BuildContext context;
    late WidgetRef ref;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Consumer(builder: (ctx, r, _) {
          context = ctx;
          ref = r;
          return const SizedBox();
        }),
      ),
    ));

    bool? result;
    var done = false;
    unawaited(ensureGrownUp(context, ref, reason: 'Editing an event needs a grown-up').then((v) {
      result = v;
      done = true;
    }));
    for (var i = 0; i < 100 && !done; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(done, isTrue, reason: 'the gate awaited policy/profiles instead of showing the PIN sheet');
    expect(result, isTrue);
    expect(
      find.byWidgetPredicate((w) => w is Semantics && w.properties.identifier == 'grownup.sheet'),
      findsNothing,
    );
  }, timeout: const Timeout(Duration(seconds: 30)));
}
