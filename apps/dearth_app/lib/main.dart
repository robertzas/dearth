import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart' show loadEmojiFont, parseTier;
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:material_ui/material_ui.dart';

import 'app/app.dart';
import 'app/display_state.dart';
import 'app/grown_up.dart';
import 'core/data/household.dart';
import 'core/db/open_db.dart';
import 'core/device_start.dart';
import 'core/env.dart';
import 'core/errors.dart';
import 'core/platform/platform.dart';
import 'core/providers.dart';
import 'core/session.dart';
import 'features/calendar/calendar_state.dart';

/// Kept alive for the app's lifetime in E2E mode (SPEC §16.3).
SemanticsHandle? _semantics;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  installErrorHandling();
  final emojiFont = loadEmojiFont(); // read alongside the database work below
  final env = AppEnv.fromPlatform();
  if (env.e2e) _semantics = SemanticsBinding.instance.ensureSemantics();
  ensureTimeZones();

  // SPEC §12.8: open the local replica and render from it before any network.
  final db = openDeviceDb();
  final sessions = SessionStore(db);
  if (env.reset) {
    await sessions.wipe();
    await sessions.save(const Session());
    replaceUrl(Uri.base.replace(queryParameters: {...Uri.base.queryParameters}..remove('reset')).toString());
  }
  var start = await DeviceStart.read(db, sessions);
  List<Override> overrides() => [
        envProvider.overrideWithValue(env),
        dbProvider.overrideWithValue(db),
        nodeIdProvider.overrideWithValue(start.nodeId),
        hlcProvider.overrideWithValue(start.clock),
        actorProvider.overrideWith((ref) => ref.watch(grownUpActorProvider)),
        commandHandlerProvider.overrideWith(appCommandHandler),
        telemetrySourceProvider.overrideWith(appTelemetry),
        initialSessionProvider.overrideWithValue(start.session),
        initialHouseholdProvider.overrideWithValue(start.household),
        savedCalendarViewProvider.overrideWithValue(start.calendarView),
        savedTierProvider.overrideWithValue(parseTier(start.perfTier)),
      ];
  if (env.forceDemo && !start.session.isReady) {
    final seeding = ProviderContainer(overrides: overrides());
    await seeding.read(sessionProvider.notifier).startDemo();
    seeding.dispose();
    start = await DeviceStart.read(db, sessions);
  }

  final container = ProviderContainer(overrides: overrides());
  await emojiFont;
  runApp(UncontrolledProviderScope(container: container, child: const DearthApp()));
  assert(_semantics != null || !env.e2e);
}
