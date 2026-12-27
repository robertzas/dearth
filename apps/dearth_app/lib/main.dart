import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart' show loadEmojiFont, parseTier;
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:material_ui/material_ui.dart';

import 'app/app.dart';
import 'app/boot_error.dart';
import 'app/display_state.dart';
import 'app/grown_up.dart';
import 'core/boot_log.dart';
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
  await _boot();
}

/// Opens the local replica and starts the app. Any failure before the first
/// frame lands on a recovery screen with retry and diagnostics instead of an
/// endless black/splash screen (OPS-5).
Future<void> _boot({bool reset = false}) async {
  try {
    await _start(reset: reset);
  } on Object catch (e, st) {
    recordError('Startup failed', e, st);
    // Persisting is best-effort; the screen still shows the current error.
    final last = await lastBootError();
    runApp(BootErrorApp(
      error: e,
      stack: st,
      lastError: last,
      onRetry: _boot,
      onReset: () => _boot(reset: true),
    ));
  }
}

Future<void> _start({bool reset = false}) async {
  final emojiFont = loadEmojiFont(); // read alongside the database work below
  final env = AppEnv.fromPlatform();
  if (env.e2e) _semantics = SemanticsBinding.instance.ensureSemantics();
  ensureTimeZones();

  // SPEC §12.8: open the local replica and render from it before any network.
  final db = openDeviceDb();
  final sessions = SessionStore(db);
  if (env.reset || reset) {
    await sessions.wipe();
    await sessions.save(const Session());
    if (!env.reset) replaceUrl(Uri.base.replace(queryParameters: {...Uri.base.queryParameters}..remove('reset')).toString());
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
  await clearBootError();
  runApp(UncontrolledProviderScope(container: container, child: const DearthApp()));
  assert(_semantics != null || !env.e2e);
}
