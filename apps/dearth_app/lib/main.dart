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
import 'core/pictures/picture_store.dart';
import 'core/platform/platform.dart';
import 'core/providers.dart';
import 'core/session.dart';
import 'core/solo/built_in_hub.dart';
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
    // Read the failure from the last boot before replacing it with this one;
    // persisting is best-effort, the screen still shows the current error.
    final last = await lastBootError();
    await recordBootError('$e\n$st');
    runApp(BootErrorApp(
      error: e,
      stack: st,
      lastError: last,
      onRetry: _boot,
      onReset: () => _boot(reset: true),
    ));
  }
}

/// Removes the one-shot `reset` flag from the URL, keeping the other query
/// parameters and the hash route (SPEC §16.3).
Uri stripResetQuery(Uri uri) {
  final params = Map<String, String>.of(uri.queryParameters);
  if (params.remove('reset') == null) return uri;
  return Uri(
    scheme: uri.scheme,
    userInfo: uri.userInfo.isEmpty ? null : uri.userInfo,
    host: uri.host.isEmpty ? null : uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
    queryParameters: params.isEmpty ? null : params,
    fragment: uri.fragment.isEmpty ? null : uri.fragment,
  );
}

/// Deletes cached Hub pictures as part of a full device reset. Best effort:
/// the cache may not exist or be readable yet.
Future<void> _clearKeptPictures() async {
  final container = ProviderContainer();
  try {
    await container.read(pictureStoreProvider)?.clear();
  } finally {
    container.dispose();
  }
}

/// Opens storage (wiping it first when [reset]) and builds the app's provider
/// container. Split from [main]/[runApp] so boot recovery can be tested
/// against a corrupt database without mounting the shell (OPS-5).
@visibleForTesting
Future<ProviderContainer> openDearth({bool reset = false, DearthDb Function()? openDb, AppEnv? env}) async {
  final emojiFont = loadEmojiFont(); // read alongside the database work below
  final environment = env ?? AppEnv.fromPlatform();
  if (environment.e2e) _semantics = SemanticsBinding.instance.ensureSemantics();
  ensureTimeZones();

  final resetting = environment.reset || reset;
  if (resetting) {
    // Delete the database files, built-in Hub data and kept pictures *before*
    // opening anything: a corrupt or migration-failing database can't be
    // opened to call sessions.wipe() on it.
    await resetLocalDatabase();
    await BuiltInHub.erase();
    await _clearKeptPictures();
  }

  // SPEC §12.8: open the local replica and render from it before any network.
  final db = (openDb ?? openDeviceDb)();
  try {
    final sessions = SessionStore(db);
    if (resetting) {
      // A fresh file is already empty; wiping also covers platforms where
      // storage deletion is unavailable (e.g. a blocked web worker). A failed
      // keystore cleanup must not send a reset device back to the error screen.
      await sessions.wipe();
      try {
        await sessions.save(const Session(), bestEffortToken: true);
      } on Object {
        // The metadata is already gone; the next start sees an empty session.
      }
      // Always drop `?reset=1` (even when it came from env) so reloading the
      // page can't wipe the device again.
      final cleaned = stripResetQuery(Uri.base);
      if (cleaned != Uri.base) replaceUrl(cleaned.toString());
    }
    var start = await DeviceStart.read(db, sessions);
    List<Override> overrides() => [
          envProvider.overrideWithValue(environment),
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
          savedPrivacyProvider.overrideWithValue(start.privacy),
        ];
    if (environment.forceDemo && start.session.isFresh) {
      final seeding = ProviderContainer(overrides: overrides());
      await seeding.read(sessionProvider.notifier).startDemo();
      seeding.dispose();
      start = await DeviceStart.read(db, sessions);
    }

    final container = ProviderContainer(overrides: overrides());
    await emojiFont;
    await clearBootError();
    return container;
  } on Object {
    try {
      await db.close();
    } on Object {
      // The failed open may also fail to close; keep the original error.
    }
    rethrow;
  }
}

Future<void> _start({bool reset = false}) async {
  final container = await openDearth(reset: reset);
  runApp(UncontrolledProviderScope(container: container, child: const DearthApp()));
  assert(_semantics != null || !AppEnv.fromPlatform().e2e);
}
