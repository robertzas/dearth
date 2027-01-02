import 'dart:async';
import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show DemoIds, demoSeedOps;
import 'package:dearth_ui/dearth_ui.dart';
import 'package:drift/drift.dart' show TableOrViewStatements;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_timezone/flutter_timezone.dart';

import '../shared/face_photo.dart';
import 'clock_check.dart';
import 'data/household.dart';
import 'env.dart';
import 'pictures/picture_store.dart';
import 'session.dart';
import 'solo/built_in_hub.dart';
import 'solo/household_move.dart';
import 'sound.dart';
import 'sync/hub_api.dart';
import 'sync/sync_client.dart';

// ───────────────────────── Bootstrap-provided values ─────────────────────────
// Overridden in main() once the database is open (SPEC §12.8: local data
// renders before any network).

final envProvider = Provider<AppEnv>((ref) => const AppEnv());
final dbProvider = Provider<DearthDb>((ref) => throw StateError('dbProvider is overridden at startup'));
final nodeIdProvider = Provider<String>((ref) => throw StateError('nodeIdProvider is overridden at startup'));
final initialSessionProvider = Provider<Session>((ref) => const Session());

final appClockProvider = Provider<AppClock>((ref) => AppClock(startAt: ref.watch(envProvider).fakeNow));
final storeProvider = Provider<SyncStore>((ref) => SyncStore(ref.watch(dbProvider)));

/// main() overrides it with one that goes on from the database's newest stamp
/// (`SyncStore.openClock`, SPEC §8.4.1).
final hlcProvider = Provider<HlcClock>((ref) => HlcClock(ref.watch(nodeIdProvider)));
final sessionStoreProvider = Provider<SessionStore>((ref) => SessionStore(ref.watch(dbProvider)));

/// How long data nothing shows stays cached: paging back a week or reopening a
/// day sheet is instant, but not every week and day ever opened is held (each
/// holds its rows) by a display that runs for a month.
const Duration kUnseenCache = Duration(minutes: 2);

/// Keeps an autoDispose provider for [d] after its last listener leaves, so
/// coming straight back (paging back, reopening a sheet) reuses it. Every
/// provider keyed by a date is one of these.
void keepFor(Ref ref, [Duration d = kUnseenCache]) {
  final link = ref.keepAlive();
  final kept = _KeptLink(link.close);
  _keptLinks.add(kept);
  Timer? timer;
  ref.onCancel(() {
    if (kept.released) return;
    timer = Timer(d, () {
      _keptLinks.remove(kept);
      kept.release();
    });
  });
  ref.onResume(() => timer?.cancel());
  ref.onDispose(() {
    timer?.cancel();
    _keptLinks.remove(kept);
  });
}

final Set<_KeptLink> _keptLinks = {};

class _KeptLink {
  _KeptLink(this._release);
  final void Function() _release;
  bool released = false;

  void release() {
    if (released) return;
    released = true;
    _release();
  }
}

/// Drops every keep-alive [keepFor] holds (SPEC §12.6 memory pressure): data
/// nobody shows is disposed now instead of after its cache window. Links
/// still watched by a screen stay alive until their last listener leaves.
void dropKeptData() {
  for (final kept in _keptLinks.toList()) {
    kept.release();
  }
  _keptLinks.clear();
}

/// Bumped when the OS signals memory pressure, so the shell drops its recent
/// offstage branch (SPEC §12.6).
final memoryPressureProvider = NotifierProvider<MemoryPressure, int>(MemoryPressure.new);

class MemoryPressure extends Notifier<int> {
  @override
  int build() => 0;

  void signal() => state++;
}

/// App-wide toasts (sync rejections, undo offers…).
final toastProvider = Provider<DToastController>((ref) {
  final c = DToastController();
  ref.onDispose(c.dispose);
  return c;
});

// ─────────────────────────────── Session ────────────────────────────────────

/// Whether a session wipe/switch is in flight (reset, unlink, pairing, move).
/// Watched by [builtInHubProvider] so its crash-restart timer cannot restart
/// the built-in Hub over an erase or stale session (SEC-9).
class SessionResetting extends Notifier<bool> {
  @override
  bool build() => false;

  void update(bool value) {
    if (state != value) state = value;
  }
}

final sessionResettingProvider = NotifierProvider<SessionResetting, bool>(SessionResetting.new);

/// Callbacks registered by session-scoped controllers (the grown-up gate) to
/// drop their state on a wipe/switch. Independent of [sessionProvider] so
/// [SessionController] can notify them without reading a provider that
/// depends on itself.
class SessionResetHooks {
  final List<Future<void> Function()> _callbacks = [];

  void add(Future<void> Function() callback) => _callbacks.add(callback);
  void remove(Future<void> Function() callback) => _callbacks.remove(callback);

  Future<void> notify() async {
    for (final callback in List.of(_callbacks)) {
      await callback();
    }
  }
}

final sessionResetHooksProvider = Provider<SessionResetHooks>((ref) => SessionResetHooks());

class SessionController extends Notifier<Session> {
  /// True when the latest Welcome identity could not be persisted; the next
  /// Welcome retries even if the in-memory role/admin already match.
  bool _identityDirty = false;
  int _identityEpoch = 0;

  /// Number of in-flight reset/unlink operations: no late Welcome identity
  /// may be applied while the paired session is being torn down (SEC-9).
  int _activeResets = 0;
  bool get _resetting => _activeResets > 0;

  @override
  Session build() => ref.watch(initialSessionProvider);

  void _updateResetting() {
    if (!ref.mounted) return;
    ref.read(sessionResettingProvider.notifier).update(_resetting);
  }

  /// Runs [action] as one session teardown/switch: bumps the identity epoch so
  /// late Welcomes or saves are stale, blocks identity writes, stops the live
  /// sync client before any local wipe/switch, and publishes the resetting
  /// flag so the built-in Hub cannot restart over an erase (SEC-9).
  Future<T> _runReset<T>(Future<T> Function(int epoch) action) async {
    final epoch = ++_identityEpoch;
    _activeResets++;
    _updateResetting();
    try {
      final client = ref.read(activeSyncClientProvider).client;
      if (client != null) await client.stop();
      return await action(epoch);
    } finally {
      _activeResets--;
      _updateResetting();
    }
  }

  static bool _sameSessionIdentity(Session a, Session b) => a.mode == b.mode && a.deviceId == b.deviceId && a.token == b.token;

  /// Clears grown-up unlock/proof/lockout/policy state for a new session and
  /// reloads the persisted policy of the current replica (SPEC §9.3, SEC-1).
  Future<void> _resetGrownUp() async {
    if (!ref.mounted) return;
    await ref.read(sessionResetHooksProvider).notify();
  }

  Future<void> _saveSession(Session s, int epoch, {bool bestEffortToken = false}) async {
    await ref.read(sessionStoreProvider).save(s, bestEffortToken: bestEffortToken, isCurrent: () => epoch == _identityEpoch);
    if (epoch != _identityEpoch) return;
    state = s;
    _identityDirty = false;
  }

  Future<void> _clearSession(int epoch) async {
    try {
      await ref.read(sessionStoreProvider).save(const Session(), bestEffortToken: true, isCurrent: () => epoch == _identityEpoch);
    } on Object {
      // Local tables are already wiped; never keep the old paired session in
      // memory just because the final metadata write or token delete failed.
    }
    if (epoch == _identityEpoch) {
      _identityDirty = false;
      state = const Session();
    }
  }

  Future<void> set(Session s) async {
    if (_resetting) throw StateError('The session is being reset');
    final epoch = ++_identityEpoch;
    final previous = state;
    await ref.read(sessionStoreProvider).save(s, isCurrent: () => epoch == _identityEpoch && !_resetting);
    if (epoch != _identityEpoch || _resetting) return;
    state = s;
    _identityDirty = false;
    if (!_sameSessionIdentity(previous, s)) await _resetGrownUp();
  }

  /// Applies the Hub's authoritative role/admin from a Welcome frame so a
  /// promotion or demotion reaches local ACL checks and persists for the next
  /// start (SPEC §9.2, SEC-15). The local state updates before persistence;
  /// a failed save stays dirty so the next Welcome retries it. A reset/unlink
  /// supersedes the save: a stale save neither writes nor clears dirty state.
  Future<void> applyHubIdentity({required String deviceId, required String role, required bool admin}) async {
    if (_resetting) return;
    final s = state;
    if (!s.isHub) return;
    final matches = s.deviceId == deviceId && s.role == role && s.admin == admin;
    if (matches && !_identityDirty) return;
    final next = matches
        ? s
        : Session(
            mode: s.mode,
            hubUrl: s.hubUrl,
            deviceId: deviceId,
            token: s.token,
            role: role,
            admin: admin,
            deviceName: s.deviceName,
          );
    final epoch = ++_identityEpoch;
    if (!matches) state = next;
    try {
      await ref.read(sessionStoreProvider).save(next, isCurrent: () => epoch == _identityEpoch && !_resetting);
      if (epoch == _identityEpoch && !_resetting) _identityDirty = false;
    } on Object {
      // Keep the in-memory ACL current; retry on the next Welcome/reconnect.
      if (epoch == _identityEpoch && !_resetting) _identityDirty = true;
    }
  }

  /// Re-reads the stored session after a secure-storage failure without
  /// touching local data (SEC-9): a retry either recovers the token or leaves
  /// the recovery screen in place.
  Future<void> retryStoredSession() async {
    final epoch = _identityEpoch;
    final previous = state;
    final loaded = await ref.read(sessionStoreProvider).load();
    if (epoch == _identityEpoch && !_resetting) {
      state = loaded;
      if (!_sameSessionIdentity(previous, loaded)) await _resetGrownUp();
    }
  }

  /// Explicit recovery-screen action: erase local data/outbox and leave
  /// storage unreadable only after the user confirmed it (SEC-9).
  Future<void> eraseAndUnpair() async {
    final s = state;
    await _runReset((epoch) async {
      // The stored mode still says Solo even when the secure token could not be
      // read (state.isSolo is false then): its built-in Hub data is part of the
      // local copy the user asked to erase.
      if (s.mode == SessionMode.solo) {
        // Deleting the household is only "done" once the built-in Hub's
        // database, blobs and secret.key are actually gone (SEC-9). Surface a
        // filesystem failure and keep the paired session so the user can retry.
        await BuiltInHub.erase();
      }
      await _startOver();
      await _clearSession(epoch);
    });
  }

  /// Wipes the local copy of a household this device has left, its pictures
  /// with it. Pairing again wipes only the rows: the pictures are the same
  /// ones, and fetching them all again is what keeping them saves.
  Future<void> _startOver() async {
    await ref.read(sessionStoreProvider).wipe();
    await _resetGrownUp();
    try {
      await ref.read(pictureStoreProvider)?.clear();
    } on Object {
      // The local tables and session are already gone; a picture-cache
      // cleanup failure must not abort the transition and leave a paired
      // session pointing at an empty replica.
    }
  }

  /// Seeds a local demo household and switches to demo mode.
  Future<void> startDemo({String? role}) => _runReset((epoch) async {
        final db = ref.read(dbProvider);
        await _startOver();
        final tz = await deviceTimeZone();
        final m = Mutator(store: ref.read(storeProvider), clock: ref.read(hlcProvider), sink: (_) async {});
        final time = HouseholdTime.named(tz, clock: ref.read(appClockProvider).now);
        final r = role ?? ref.read(envProvider).role ?? DeviceRole.kitchen;
        await m.commit([
          ...householdDefaultOps(m, timezone: tz),
          ...await demoSeedOps(m, time),
          m.makeOp('devices', Session.demoDeviceId, {'name': 'This display', 'role': r, 'platform': AppEnv.platformName}),
          // Faces with no photo behind them (no Hub): each shows its emoji.
          if (ref.read(envProvider).demoFaces)
            for (final id in [DemoIds.mom, DemoIds.dad, DemoIds.ava, DemoIds.dog])
              m.makeOp('profiles', id, {'avatar_blob': FaceCrop('demo-$id', aspect: 1, x: 0, y: 0, w: 1).encode()}),
        ]);
        await db.kvSet('demo.seeded', time.today().iso);
        await _saveSession(Session(mode: SessionMode.demo, role: r, admin: true, deviceName: 'This display'), epoch);
      });

  /// Sets this device up as just the Toybox for one kid (SPEC §7.2 "Toybox
  /// only"): a household of the kid and a grown-up with [pin] (the Toybox
  /// settings and leaving the mode need one), nothing else, nothing
  /// synced. [age] in years picks the games that suit them first; the
  /// birthday is the first of this month that many years ago, close enough
  /// for that.
  Future<void> startToybox({required String kid, required int age, required String pin, String? grownUp}) => _runReset((epoch) async {
        final db = ref.read(dbProvider);
        await _startOver();
        final tz = await deviceTimeZone();
        final m = Mutator(store: ref.read(storeProvider), clock: ref.read(hlcProvider), sink: (_) async {});
        final time = HouseholdTime.named(tz, clock: ref.read(appClockProvider).now);
        final today = time.today();
        final birthday = LocalDate(today.year - age, today.month, 1);
        final adult = grownUp?.trim().isNotEmpty ?? false ? grownUp!.trim() : 'Grown-up';
        await m.commit([
          ...householdDefaultOps(m, timezone: tz, name: '${kid.trim()}’s Toybox'),
          m.makeOp('profiles', newId(), {
            'name': kid.trim(), 'role': ProfileRole.child, 'color': 8, 'emoji': '🧒', 'birthday': birthday.iso, //
            'kid_stage': KidStage.forAge(age.toDouble()), 'buddy': 'bunny', 'sort_key': 'a',
          }),
          m.makeOp('profiles', newId(), {'name': adult, 'role': ProfileRole.adult, 'color': 3, 'emoji': '🧑', 'pin_hash': hashPin(pin), 'sort_key': 'b'}),
          m.makeOp('devices', Session.demoDeviceId, {'name': 'This tablet', 'role': DeviceRole.kidRoom, 'platform': AppEnv.platformName}),
        ]);
        await db.kvSet('toybox.since', today.iso);
        await _saveSession(const Session(mode: SessionMode.toybox, role: DeviceRole.kidRoom, admin: true, deviceName: 'This tablet'), epoch);
      });

  /// Runs this device on its own (SPEC §7.2 "Solo mode"): a fresh Hub built
  /// into the app, holding a household named [family] with one grown-up
  /// ([grownUp], [pin]), and this device paired to it as an admin.
  Future<void> startSolo({required String family, required String grownUp, required String pin, required String role, required String deviceName}) =>
      _runReset((epoch) async {
        await _startOver();
        await BuiltInHub.erase();
        final hub = await BuiltInHub.start(
          timezone: await deviceTimeZone(),
          enroll: (name: deviceName, role: role),
          setup: [
            ('households', Ids.household, {'name': family}),
            ('profiles', newId(), {'name': grownUp, 'role': ProfileRole.adult, 'color': 3, 'emoji': '🧑', 'pin_hash': hashPin(pin), 'sort_key': 'a'}),
          ],
        );
        await _adopt(hub, await _claim(hub, deviceName), deviceName, epoch);
      });

  /// Moves this device from its Hub to one built into the app, bringing the
  /// family's data along (SPEC §7.2). Copying everything out needs admin
  /// rights there: this device's, or the Hub's admin [password]. The Hub
  /// keeps its copy; this device simply stops syncing with it.
  Future<void> runOnThisDevice({String? password, MoveProgress? onProgress}) async {
    final s = state;
    if (s.mode != SessionMode.hub || !s.isHub) throw StateError('Not paired with a Hub');
    final from = HubApi(Uri.parse(s.hubUrl!), token: s.token, adminPassword: s.admin ? null : password);
    final name = s.deviceName ?? 'This display';
    try {
      // Admin rights first, before anything is started or copied.
      await from.missingBlobs(const []);
      final household = await (ref.read(dbProvider).select(ref.read(dbProvider).households)..where((h) => h.id.equals(Ids.household))).getSingleOrNull();
      onProgress?.call('Starting the Hub on this device…', null);
      await BuiltInHub.erase();
      final hub = await BuiltInHub.start(timezone: household?.timezone ?? await deviceTimeZone(), enroll: (name: name, role: s.role));
      final paired = await _claim(hub, name);
      final to = HubApi(hub.url, token: paired.token);
      try {
        await moveHousehold(from, to, onProgress: onProgress);
      } on Object {
        await BuiltInHub.erase();
        rethrow;
      } finally {
        to.close();
      }
      // The built-in Hub has the pictures now: stop the old live client before
      // wiping the old Hub's local replica and switching sessions (SEC-9).
      await _runReset((epoch) async {
        await _startOver();
        await _adopt(hub, paired, name, epoch);
      });
    } finally {
      from.close();
    }
  }

  /// Moves a household running on its own to the Hub at [target] (its admin
  /// [password]), then pairs this device there and removes the built-in Hub
  /// (SPEC §7.2). The family's data, photos and pictures come along; where
  /// the Hub already has the same rows, this household's win.
  Future<void> moveToHub(Uri target, String password, {MoveProgress? onProgress}) async {
    final s = state;
    if (!s.isSolo) throw StateError('Not running on its own');
    // Its own client: hubApiProvider watches this session, so reading it
    // from here is a dependency cycle.
    final from = HubApi(Uri.parse(s.hubUrl!), token: s.token);
    final to = HubApi(target, adminPassword: password);
    try {
      await to.health();
      // A wrong password stops here, before anything is copied.
      await to.missingBlobs(const []);
      await moveHousehold(from, to, onProgress: onProgress);
      onProgress?.call('Connecting this device…', null);
      final ticket = await to.startPairing(name: s.deviceName ?? 'Display', platform: AppEnv.platformName, role: s.role);
      await to.approveWithPassword(password, ticket.code, role: s.role, name: s.deviceName);
      final r = await to.pairingStatus(ticket);
      if (!r.approved) throw HubApiException(0, 'pairing_failed', 'The Hub didn’t pair this device. Try again.');
      await _runReset((epoch) async {
        await _pairWith(target, r, name: s.deviceName, epoch: epoch);
        await BuiltInHub.erase();
      });
    } finally {
      from.close();
      to.close();
    }
  }

  Future<PairResult> _claim(BuiltInHub hub, String name) async {
    final api = HubApi(hub.url);
    try {
      final r = await api.claim(hub.enrollCode!, platform: AppEnv.platformName, name: name);
      if (!r.approved) throw StateError('The built-in Hub didn’t pair this device (${r.status})');
      return r;
    } finally {
      api.close();
    }
  }

  Future<void> _adopt(BuiltInHub hub, PairResult r, String name, int epoch) => _saveSession(
        Session(
          mode: SessionMode.solo,
          hubUrl: hub.url.toString(),
          deviceId: r.deviceId,
          token: r.token,
          role: r.role ?? DeviceRole.kitchen,
          admin: true,
          deviceName: name,
        ),
        epoch,
      );

  Future<void> _pairWith(Uri hub, PairResult r, {required String? name, required int epoch}) async {
    await ref.read(sessionStoreProvider).wipe();
    await _resetGrownUp();
    await _saveSession(
      Session(
        mode: SessionMode.hub,
        hubUrl: hub.toString(),
        deviceId: r.deviceId,
        token: r.token,
        role: r.role ?? DeviceRole.kitchen,
        admin: r.admin,
        deviceName: name,
      ),
      epoch,
    );
  }

  /// Completes pairing with a Hub (SPEC §9.2). Local data is replaced by the
  /// Hub snapshot on first sync.
  Future<void> pairedWith(Uri hub, PairResult r, {String? name}) => _runReset((epoch) => _pairWith(hub, r, name: name, epoch: epoch));

  /// The Hub turned this device away (SPEC §9.2): back to onboarding to pair
  /// again, keeping the Hub's address, this device's name and its role so the
  /// form starts filled in. The local copy stays until the new pairing
  /// replaces it with the Hub's snapshot, unless [erase] is requested for a
  /// restricted role that has no local PIN hash to verify.
  Future<void> pairAgain({bool erase = false}) async {
    final s = state;
    await _runReset((epoch) async {
      if (erase) await _startOver();
      await _saveSession(Session(hubUrl: s.hubUrl, role: s.role, deviceName: s.deviceName), epoch);
      if (!erase) await _resetGrownUp();
    });
  }

  /// Forgets the Hub or demo data and returns to onboarding. On its own,
  /// that deletes the household: the built-in Hub held the only copy. A
  /// display leaving a Hub asks it to drop this device from its list first.
  Future<void> reset() async {
    final s = state;
    await _runReset((epoch) async {
      if (s.mode == SessionMode.solo) {
        // Keep the session and local copy until the built-in Hub data is really
        // deleted, so a failed erase never reports success with the family's
        // database/secret.key still on disk (SEC-9).
        await BuiltInHub.erase();
      }
      if (s.mode == SessionMode.hub && s.isHub) {
        try {
          await ref.read(hubApiProvider)?.forgetThisDevice();
        } on Object {
          // Best effort: this device still leaves the Hub and wipes its copy.
        }
      }
      await _startOver();
      await _clearSession(epoch);
    });
  }
}

final sessionProvider = NotifierProvider<SessionController, Session>(SessionController.new);

/// IANA zone of this device (falls back to the demo household's zone).
Future<String> deviceTimeZone() async {
  try {
    final info = await FlutterTimezone.getLocalTimezone();
    final name = info.identifier;
    if (locationOrUtc(name).name == name) return name;
  } on Object {
    // Platform without the plugin: fall through.
  }
  return 'America/Denver';
}

// ──────────────────────────────── Hub & sync ────────────────────────────────

/// The Hub built into this app while the device runs on its own (SPEC §7.2
/// "Solo mode"): started with the app on the port it had last time (when
/// free), stopped when the device leaves the mode, started again if it
/// ever falls over.
final builtInHubProvider = FutureProvider<BuiltInHub?>((ref) async {
  final solo = ref.watch(sessionProvider.select((s) => s.isSolo));
  final resetting = ref.watch(sessionResettingProvider);
  if (!solo || resetting || !BuiltInHub.supported) return null;
  final saved = Uri.parse(ref.read(sessionProvider).hubUrl!);
  var disposed = false;
  Timer? restart;
  BuiltInHub? hub;
  // Register before awaiting start: a reset/switch during startup must still
  // stop the started Hub instead of leaking an untracked isolate.
  ref.onDispose(() {
    disposed = true;
    restart?.cancel();
    final active = hub;
    if (active != null) unawaited(active.stop());
  });
  final BuiltInHub active;
  final running = BuiltInHub.current;
  if (running != null && running.url == saved) {
    active = running;
  } else {
    final timezone = await deviceTimeZone();
    if (disposed) return null;
    final started = await BuiltInHub.start(port: saved.port, timezone: timezone);
    if (disposed) {
      unawaited(started.stop());
      return null;
    }
    active = started;
  }
  hub = active;
  unawaited(active.exited.then((_) {
    if (disposed || ref.read(sessionResettingProvider)) return;
    final s = ref.read(sessionProvider);
    if (!s.isSolo || s.hubUrl != saved.toString()) return;
    restart = Timer(const Duration(seconds: 2), () {
      if (disposed || ref.read(sessionResettingProvider)) return;
      final current = ref.read(sessionProvider);
      if (!current.isSolo || current.hubUrl != saved.toString()) return;
      ref.invalidateSelf();
    });
  }));
  if (active.url != saved) {
    try {
      await ref.read(sessionProvider.notifier).set(ref.read(sessionProvider).copyWith(hubUrl: active.url.toString()));
    } on StateError {
      return disposed ? null : active;
    }
    if (disposed) return null;
  }
  return active;
});

final hubApiProvider = Provider<HubApi?>((ref) {
  // Only connection identity rebuilds the API client: a role/admin update from
  // Welcome must not close and reopen the HTTP client or sync socket.
  final conn = ref.watch(sessionProvider.select((s) => (s.mode, s.hubUrl, s.token)));
  final isHub = (conn.$1 == SessionMode.hub || conn.$1 == SessionMode.solo) && conn.$2 != null && conn.$3 != null;
  if (!isHub) return null;
  final isSolo = conn.$1 == SessionMode.solo;
  // On its own, the API is there once the built-in Hub has started.
  if (isSolo && ref.watch(builtInHubProvider).value == null) return null;
  final api = HubApi(
    Uri.parse(conn.$2!),
    token: conn.$3,
    // A built-in Hub can't forget this device; a real one can (removed, or set up again).
    // A reply can land after this client was replaced (a new session): only
    // a live one speaks for this device.
    onUnauthorized: conn.$1 == SessionMode.hub
        ? () {
            if (ref.mounted) ref.read(hubUnpairedProvider.notifier).mark();
          }
        : null,
  );
  ref.onDispose(api.close);
  return api;
});

/// True once the Hub has turned this device's token away: by a 401 to any
/// call, or by refusing the sync connection. Every Hub call would fail the
/// same way, so the app stops acting paired and says so once, with a way to
/// pair again (SPEC §9.2), instead of each button showing the Hub's error.
/// A new session (paired again, or another mode) clears it.
class HubUnpaired extends Notifier<bool> {
  @override
  bool build() {
    final conn = ref.watch(sessionProvider.select((s) => (s.mode, s.isHub, s.hubUrl, s.token)));
    if (conn.$1 != SessionMode.hub || !conn.$2 || conn.$3 == null || conn.$4 == null) return false;
    ref.listen(syncStateProvider, (_, next) {
      if (next.value?.phase == SyncPhase.unauthorized) mark();
    });
    return ref.read(syncStateProvider).value?.phase == SyncPhase.unauthorized;
  }

  void mark() {
    if (!state) state = true;
  }
}

final hubUnpairedProvider = NotifierProvider<HubUnpaired, bool>(HubUnpaired.new);

/// Handles remote commands; replaced by the app shell once it is mounted.
final commandHandlerProvider = Provider<CommandHandler>((ref) => (cmd, args) async => {'handled': false});

/// Extra telemetry fields (frame stats, display class…); set by the shell.
final telemetrySourceProvider = Provider<Map<String, Object?> Function()>((ref) => () => const {});

/// Holds the live sync client without watching the session, so reset/unlink
/// can stop it before the session provider notifies and disposes it (SEC-9)
/// without SessionController reading a provider that depends on itself.
class ActiveSyncClient {
  SyncClient? client;
}

final activeSyncClientProvider = Provider<ActiveSyncClient>((ref) => ActiveSyncClient());

final syncClientProvider = Provider<SyncClient?>((ref) {
  final conn = ref.watch(sessionProvider.select((s) => (s.mode, s.hubUrl, s.token)));
  final api = ref.watch(hubApiProvider);
  final isHub = (conn.$1 == SessionMode.hub || conn.$1 == SessionMode.solo) && conn.$2 != null && conn.$3 != null;
  if (!isHub || api == null) return null;
  // Nothing goes to the Hub stamped with a clock that isn't set yet.
  if (!ref.watch(clockSetProvider)) return null;
  final env = ref.watch(envProvider);
  final session = ref.read(sessionProvider);
  final client = SyncClient(
    db: ref.watch(dbProvider),
    store: ref.watch(storeProvider),
    clock: ref.watch(hlcProvider),
    api: api,
    token: conn.$3!,
    appVersion: env.appVersion,
    platform: AppEnv.platformName,
    initialRole: session.role,
    initialAdmin: session.admin,
    initialDeviceId: session.deviceId,
    onWelcome: (w) {
      if (!ref.mounted) return;
      unawaited(ref.read(sessionProvider.notifier).applyHubIdentity(deviceId: w.deviceId, role: w.role, admin: w.admin));
    },
    onRejected: (rejected) => ref.read(toastProvider).show(
          rejected.any((r) => r.reason.startsWith('acl')) ? 'That change needs a grown-up' : 'One change couldn’t be saved',
          emoji: '↩️',
          tone: DBannerTone.warning,
        ),
    onCommand: (cmd, args) => ref.read(commandHandlerProvider)(cmd, args),
    telemetry: () => ref.read(telemetrySourceProvider)(),
  );
  ref.listen(sessionProvider.select((s) => (s.deviceId, s.role, s.admin)), (_, next) {
    client.updateIdentity(deviceId: next.$1, role: next.$2, admin: next.$3);
  });
  final active = ref.watch(activeSyncClientProvider);
  active.client = client;
  client.start();
  ref.onDispose(() {
    if (identical(active.client, client)) active.client = null;
    unawaited(client.dispose());
  });
  return client;
});

final syncStateProvider = StreamProvider<SyncState>((ref) {
  final c = ref.watch(syncClientProvider);
  if (c == null) return Stream.value(const SyncState(SyncPhase.idle));
  final out = StreamController<SyncState>();
  out.add(c.state);
  final sub = c.states.listen(out.add);
  ref.onDispose(() {
    unawaited(sub.cancel());
    unawaited(out.close());
  });
  return out.stream;
});

/// Local changes waiting for the Hub (shown when sync is degraded).
final outboxCountProvider = StreamProvider<int>((ref) {
  final db = ref.watch(dbProvider);
  return db.outbox.count().watchSingle();
});

// ─────────────────────────────── Writing ────────────────────────────────────

/// The actor stamped on gated ops (`profile:<id>` while grown-up mode is
/// unlocked). Overridden by the grown-up controller.
final actorProvider = Provider<String?>((ref) => null);

final mutatorProvider = Provider<Mutator>((ref) {
  final db = ref.watch(dbProvider);
  final session = ref.watch(sessionProvider);
  final hub = session.isHub;
  // Follow the synced device row (and the Welcome-updated session role) so a
  // Hub role change updates local ACLs immediately (SEC-15). A restricted
  // Welcome role wins over a stale devices row so a demotion takes effect on
  // the spot, before the forced snapshot replaces the row.
  final rowRole = ref.watch(deviceSettingsProvider.select((d) => d.role));
  final role = session.role == DeviceRole.kidRoom || session.role == DeviceRole.custom ? session.role : rowRole;
  return Mutator(
    store: ref.watch(storeProvider),
    clock: ref.watch(hlcProvider),
    role: hub ? role : null,
    deviceId: hub ? session.effectiveDeviceId : null,
    sink: hub
        ? (ops) async {
            final now = DateTime.now().millisecondsSinceEpoch;
            await db.batch((b) => b.insertAll(db.outbox, [
                  for (final op in ops) OutboxCompanion.insert(opId: op.id, opJson: jsonEncode(op.toJson()), createdMs: now),
                ]));
          }
        : (_) async {},
  );
});

/// Every synced write in the app goes through this (AGENTS.md rule 2):
/// it stamps HLCs, applies locally, queues for the Hub and nudges sync.
class DataWriter {
  DataWriter(this._mutator, this._afterCommit, this._actor);
  final Mutator _mutator;
  final void Function() _afterCommit;
  final String? Function() _actor;

  Op op(String table, String id, Map<String, Object?> fields, {OpKind kind = OpKind.upsert}) =>
      _mutator.makeOp(table, id, fields, kind: kind, actor: _actor());

  Future<void> commit(List<Op> ops) async {
    await _mutator.commit(ops);
    _afterCommit();
  }

  Future<void> upsert(String table, String id, Map<String, Object?> fields) => commit([op(table, id, fields)]);

  Future<String> create(String table, Map<String, Object?> fields) async {
    final id = newId();
    await upsert(table, id, fields);
    return id;
  }

  Future<void> insertOnly(String table, String id, Map<String, Object?> fields) => commit([op(table, id, fields, kind: OpKind.insertOnly)]);

  Future<void> delete(String table, String id) => commit([op(table, id, const {}, kind: OpKind.delete)]);
}

final writerProvider = Provider<DataWriter>((ref) {
  final m = ref.watch(mutatorProvider);
  return DataWriter(m, () => ref.read(syncClientProvider)?.kick(), () => ref.read(actorProvider));
});

/// The sound player honoring this display's Sounds accessibility setting
/// (FR-SET-04): silent while Sounds is off. The device row defaults to sounds
/// on, so startup and reminders keep working while settings load.
final effectiveSoundProvider = Provider<SoundPlayer>((ref) {
  if (!ref.watch(deviceSettingsProvider.select((s) => s.sounds))) return const SilentSound();
  return ref.watch(soundProvider);
});

// ───────────────────────────────── Time ─────────────────────────────────────

/// Ticks at every minute boundary of the UI clock. Only clocks, countdowns
/// and "today" derive from this (SPEC §12.4: nothing else listens to time).
final minuteProvider = StreamProvider<DateTime>((ref) {
  final clock = ref.watch(appClockProvider);
  final out = StreamController<DateTime>();
  Timer? timer;
  void schedule() {
    // Measure to the next epoch-minute boundary, not with a local DateTime:
    // appClockProvider may return a TZDateTime in another zone (or a fixed
    // test clock), and mixing that with the host zone can make the delay
    // negative and spin the timer forever.
    final nowMs = clock.now().millisecondsSinceEpoch;
    final nextMs = nowMs - nowMs % 60000 + 60000;
    timer = Timer(Duration(milliseconds: nextMs - nowMs) + const Duration(milliseconds: 15), () {
      out.add(clock.now());
      schedule();
    });
  }

  out.add(clock.now());
  schedule();
  ref.onDispose(() {
    timer?.cancel();
    unawaited(out.close());
  });
  return out.stream;
});

/// Current minute as epoch ms (rounded down), for countdowns.
final nowMinuteMsProvider = Provider<int>((ref) {
  final now = ref.watch(minuteProvider).value ?? ref.watch(appClockProvider).now();
  return now.millisecondsSinceEpoch - now.millisecondsSinceEpoch % 60000;
});
