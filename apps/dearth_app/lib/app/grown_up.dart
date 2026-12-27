import 'dart:async';
import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/data/household.dart';
import '../core/providers.dart';
import '../core/sync/hub_api.dart';

/// Grown-up mode (SPEC §9.3): adult actions on shared displays need a PIN,
/// relock after 2 minutes idle, and show a visible lock state.
@immutable
class GrownUpState {
  const GrownUpState({this.profileId, this.proof, this.untilMs = 0, this.failures = 0, this.lockedUntilMs = 0});

  /// The adult who unlocked (stamped as the actor on gated ops).
  final String? profileId;

  /// Hub-minted proof (SEC-1), carried in the op actor for non-admin devices.
  final String? proof;
  final int untilMs;
  final int failures;
  final int lockedUntilMs;

  bool unlockedAt(int nowMs) => profileId != null && untilMs > nowMs;
}

/// Whether this paired Hub display's role has PIN hashes withheld (SEC-3):
/// kid-room and custom devices never receive `profiles.pin_hash`. Their lack
/// of hashes says nothing about whether the household has a PIN, so the gate
/// treats a PIN as required and verifies it only through the Hub.
final _hiddenPinHashesProvider = Provider<bool>((ref) {
  final session = ref.watch(sessionProvider);
  if (!session.isHub) return false;
  final deviceRole = ref.watch(deviceSettingsProvider.select((s) => s.role));
  bool hidden(String role) => role == DeviceRole.kidRoom || role == DeviceRole.custom;
  return hidden(session.role) || hidden(deviceRole);
});

/// The adult owner bound to a personal device's `devices` row (SEC-1), once
/// profiles are loaded. Null while loading, unknown or not an adult.
final _personalOwnerIdProvider = Provider<String?>((ref) {
  if (!ref.watch(deviceSettingsProvider.select((s) => s.isPersonal))) return null;
  final device = ref.watch(thisDeviceProvider).value;
  final people = ref.watch(profilesProvider).value;
  final ownerId = device?.ownerProfileId;
  if (people == null || ownerId == null) return null;
  return people.any((p) => p.id == ownerId && _isAdult(p)) ? ownerId : null;
});

class GrownUpController extends Notifier<GrownUpState> {
  static const unlockFor = Duration(minutes: 2);
  static const maxFailures = 5;
  static const lockout = Duration(seconds: 30);
  static const _lockoutKey = 'grownup.lockout';
  Timer? _relock;
  int _revision = 0;

  @override
  GrownUpState build() {
    // Keep profiles alive even on screens with no family widget (a Toybox
    // game, a phone without Home): a paused provider must not look like "no
    // PINs configured" and fail open (SEC-2/ARCH-1).
    ref.listen(profilesProvider, (_, _) {});
    ref.onDispose(() => _relock?.cancel());
    Future.microtask(_restoreLockout);
    return const GrownUpState();
  }

  int get _now => ref.read(appClockProvider).nowMs();

  /// Whether adult actions are allowed right now without a prompt. Unknown
  /// (loading/error) profile state fails closed.
  bool get isOpen {
    final s = ref.read(deviceSettingsProvider);
    if (s.isPersonal) {
      if (ref.read(_personalOwnerIdProvider) != null) return true;
      final profiles = ref.read(profilesProvider);
      if (!profiles.hasValue) return false;
      if (!_hasAdultPin(profiles.requireValue)) return true;
      return state.unlockedAt(_now);
    }
    if (ref.read(_hiddenPinHashesProvider)) {
      // Kid-room/custom: hashes are withheld, so a PIN is required and a
      // Hub-minted proof is the only way to open the gate (SEC-2/SEC-3).
      return state.unlockedAt(_now) && state.proof != null;
    }
    final pins = ref.read(profilesProvider);
    if (!pins.hasValue) return false;
    if (!_hasAdultPin(pins.requireValue)) return true;
    return state.unlockedAt(_now);
  }

  Future<void> _restoreLockout() async {
    if (!ref.mounted) return;
    final epoch = _revision;
    final db = ref.read(dbProvider);
    final raw = await db.kvGet(_lockoutKey);
    if (!ref.mounted || _revision != epoch) return;
    if (state.profileId != null || state.failures != 0 || state.lockedUntilMs > 0) return;
    if (raw == null) return;
    try {
      final j = jsonDecode(raw) as Map<String, Object?>;
      final failures = (j['failures'] as num?)?.toInt() ?? 0;
      final lockedUntilMs = (j['lockedUntilMs'] as num?)?.toInt() ?? 0;
      // Only restore while nothing has changed in this process meanwhile
      // (a wrong PIN, an unlock or a lock outranks the stored record).
      if (!ref.mounted || _revision != epoch) return;
      final now = _now;
      final nextLocked = lockedUntilMs > now ? lockedUntilMs : 0;
      if (failures == 0 && nextLocked == 0) return;
      _revision++;
      state = GrownUpState(failures: failures, lockedUntilMs: nextLocked);
    } on Object {
      // Corrupt lockout record: start clean.
    }
  }

  Future<void> _saveLockout({required int failures, required int lockedUntilMs}) async {
    try {
      final db = ref.read(dbProvider);
      await db.kvSet(_lockoutKey, jsonEncode({'failures': failures, 'lockedUntilMs': lockedUntilMs}));
    } on Object {
      // Lockout persistence is best-effort; memory still enforces it.
    }
  }

  Future<bool> _recordFailure() async {
    if (!ref.mounted) return false;
    final failures = state.failures + 1;
    final lockUntil = failures >= maxFailures ? _now + lockout.inMilliseconds : 0;
    final nextFailures = failures >= maxFailures ? 0 : failures;
    _revision++;
    state = GrownUpState(failures: nextFailures, lockedUntilMs: lockUntil);
    await _saveLockout(failures: nextFailures, lockedUntilMs: lockUntil);
    return false;
  }

  static bool _validPinFormat(String pin) => RegExp(r'^\d{4,6}$').hasMatch(pin);

  /// Verifies [pin] against every adult's hash. Returns success. Reads the
  /// hashes directly from the database so a paused/empty provider can never
  /// skip the check (SEC-2). On a Hub display it obtains a device-bound proof
  /// (SEC-1); without one, a non-admin device fails closed for actors whose
  /// authority requires a proof.
  Future<bool> unlock(String pin) async {
    if (state.lockedUntilMs > _now) return false;
    if (state.profileId != null && !state.unlockedAt(_now)) lock();
    if (!_validPinFormat(pin)) return _recordFailure();
    final restricted = ref.read(_hiddenPinHashesProvider);
    final session = ref.read(sessionProvider);
    final paired = session.isHub;
    final api = ref.read(hubApiProvider);
    final onHub = api != null && paired;
    final personalDevice = ref.read(deviceSettingsProvider).isPersonal;
    final db = ref.read(dbProvider);

    var match = null as String?;
    var rows = const <Profile>[];
    var adults = const <Profile>[];
    if (!restricted) {
      rows = await (db.select(db.profiles)..where((p) => p.deleted.equals(false))..where((p) => p.archived.equals(false))).get();
      if (!ref.mounted) return false;
      adults = rows.where(_isAdult).where((p) => p.pinHash != null && p.pinHash!.trim().isNotEmpty).toList();
      if (adults.isNotEmpty) {
        // Off the UI isolate where available: PBKDF2 takes ~200 ms on T1.
        match = await compute(_findMatch, (pin, [for (final p in adults) (p.id, p.pinHash!)]));
        if (!ref.mounted) return false;
      }
    }

    var proof = null as String?;
    var proofProfile = null as String?;
    var proofUntilMs = null as int?;
    var hubUnavailable = paired && api == null;
    if (onHub && (restricted || match != null || adults.isEmpty)) {
      try {
        final r = await api.unlockGrownUp(pin);
        if (!ref.mounted) return false;
        proof = r.proof;
        proofProfile = r.profileId;
        proofUntilMs = r.untilMs;
      } on HubApiException catch (e) {
        if (!ref.mounted) return false;
        if (e.status == 403 || e.status == 400 || e.status == 429) {
          match = null;
        } else {
          hubUnavailable = true;
        }
      }
    }
    if (!ref.mounted) return false;

    String? granted;
    if (restricted) {
      // Hashes are never used here: only the Hub's answer can open the gate.
      if (proof != null && proofProfile != null) granted = proofProfile;
    } else if (adults.isEmpty) {
      if (proof != null && proofProfile != null) granted = proofProfile;
    } else {
      granted = proofProfile ?? match;
      if (granted != null && proof == null && paired) {
        // Offline local-PIN unlock is only authority when policy says the
        // actor needs no proof (admin device, personal owner, no adult PINs).
        if (!_actorWithoutProofAllowed(profileId: granted, rows: rows, personalDevice: personalDevice, admin: session.admin)) {
          granted = null;
        }
      }
    }
    if (granted == null) {
      if (hubUnavailable && (restricted || match != null)) {
        // The PIN may be right; the Hub is just unreachable. Stay locked and
        // do not pretend to be unlocked without a proof (SEC-1).
        lock();
        return false;
      }
      return _recordFailure();
    }

    final now = _now;
    final until = proof != null ? proofUntilMs : now + unlockFor.inMilliseconds;
    if (until == null || (proof != null && until <= now)) {
      // An already-expired proof (clock skew) is not an unlock.
      return false;
    }
    _revision++;
    state = GrownUpState(profileId: granted, proof: proof, untilMs: until);
    await _saveLockout(failures: 0, lockedUntilMs: 0);
    if (!ref.mounted) return false;
    _scheduleRelock();
    return true;
  }

  bool _actorWithoutProofAllowed({required String profileId, required List<Profile> rows, required bool personalDevice, required bool admin}) {
    if (admin) return true;
    final actor = rows.where((p) => p.id == profileId && _isAdult(p)).firstOrNull;
    if (actor == null) return false;
    if (personalDevice) {
      final device = ref.read(thisDeviceProvider).value;
      if (device != null && device.ownerProfileId == profileId) return true;
    }
    return !_hasAdultPin(rows);
  }

  static String? _findMatch((String, List<(String, String)>) args) {
    final (pin, hashes) = args;
    for (final (id, hash) in hashes) {
      if (verifyPin(pin, hash)) return id;
    }
    return null;
  }

  /// Extends the unlock window on activity while unlocked. A Hub proof has a
  /// fixed lifetime (SEC-1): activity never extends past it; the adult has to
  /// enter the PIN again to mint a new proof.
  void touch() {
    final now = _now;
    if (state.profileId != null && !state.unlockedAt(now)) {
      lock();
      return;
    }
    if (!state.unlockedAt(now)) return;
    if (state.proof != null) {
      _scheduleRelock();
      return;
    }
    _revision++;
    state = GrownUpState(profileId: state.profileId, untilMs: now + unlockFor.inMilliseconds);
    _scheduleRelock();
  }

  void lock() {
    _revision++;
    _relock?.cancel();
    state = const GrownUpState();
  }

  void _scheduleRelock() {
    _relock?.cancel();
    if (state.profileId == null) return;
    final remaining = state.untilMs - _now;
    if (remaining <= 0) {
      lock();
      return;
    }
    _relock = Timer(Duration(milliseconds: remaining), () {
      if (ref.mounted) lock();
    });
  }
}

bool _isAdult(Profile p) => p.role == ProfileRole.adult || p.role == ProfileRole.caregiver;

bool _hasAdultPin(Iterable<Profile> people) => people.any((p) => _isAdult(p) && p.pinHash != null && p.pinHash!.trim().isNotEmpty);

final grownUpProvider = NotifierProvider<GrownUpController, GrownUpState>(GrownUpController.new);

/// Whether any adult has a PIN, as a tri-state: loading/error must never be
/// read as "no PINs configured" (SEC-2/ARCH-1). On kid-room/custom roles the
/// hashes are withheld (SEC-3), so their absence is not evidence of no PIN:
/// treat a PIN as required.
final pinsConfiguredProvider = Provider<AsyncValue<bool>>((ref) {
  final profiles = ref.watch(profilesProvider);
  if (ref.watch(_hiddenPinHashesProvider)) return profiles.whenData((_) => true);
  return profiles.whenData(_hasAdultPin);
});

/// Reactive gate state used by screens: false while profiles are loading or
/// errored, true only on a personal device or when loaded with no adult PIN,
/// else whether a grown-up has unlocked.
final grownUpOpenProvider = Provider<bool>((ref) {
  if (ref.watch(deviceSettingsProvider.select((s) => s.isPersonal))) {
    if (ref.watch(_personalOwnerIdProvider) != null) return true;
    final profiles = ref.watch(profilesProvider);
    if (!profiles.hasValue) return false;
    if (!_hasAdultPin(profiles.requireValue)) return true;
    final s = ref.watch(grownUpProvider);
    return s.unlockedAt(ref.watch(appClockProvider).nowMs());
  }
  if (ref.watch(_hiddenPinHashesProvider)) {
    final s = ref.watch(grownUpProvider);
    return s.unlockedAt(ref.watch(appClockProvider).nowMs()) && s.proof != null;
  }
  final pins = ref.watch(pinsConfiguredProvider);
  if (!pins.hasValue) return false;
  if (pins.requireValue != true) return true;
  final s = ref.watch(grownUpProvider);
  return s.unlockedAt(ref.watch(appClockProvider).nowMs());
});

/// Lock indicator state for the shell (null = loaded and no PINs configured;
/// false while loading/errored so controls fail closed).
final grownUpUnlockedProvider = Provider<bool?>((ref) {
  if (ref.watch(deviceSettingsProvider.select((s) => s.isPersonal))) {
    if (ref.watch(_personalOwnerIdProvider) != null) return true;
    final profiles = ref.watch(profilesProvider);
    if (!profiles.hasValue) return false;
    if (!_hasAdultPin(profiles.requireValue)) return true;
    final s = ref.watch(grownUpProvider);
    return s.unlockedAt(ref.watch(appClockProvider).nowMs());
  }
  if (ref.watch(_hiddenPinHashesProvider)) {
    final s = ref.watch(grownUpProvider);
    return s.unlockedAt(ref.watch(appClockProvider).nowMs()) && s.proof != null;
  }
  final pins = ref.watch(pinsConfiguredProvider);
  if (!pins.hasValue) return false;
  if (pins.requireValue != true) return null;
  final s = ref.watch(grownUpProvider);
  return s.unlockedAt(ref.watch(appClockProvider).nowMs());
});

/// The actor for gated ops: the unlocked adult (with its Hub proof when one
/// was minted), else the device owner on a personal device (only when that
/// owner is an adult), else the first adult when PINs are loaded and none
/// exist. Unknown state and kid-room/custom without a proof return null.
final grownUpActorProvider = Provider<String?>((ref) {
  final now = ref.watch(appClockProvider).nowMs();
  final s = ref.watch(grownUpProvider);
  final restricted = ref.watch(_hiddenPinHashesProvider);
  if (s.unlockedAt(now) && s.profileId != null && (!restricted || s.proof != null)) {
    return 'profile:${s.profileId}${s.proof == null ? '' : '#${s.proof}'}';
  }
  if (restricted) return null;
  final people = ref.watch(profilesProvider).value ?? const <Profile>[];
  if (ref.watch(deviceSettingsProvider.select((s) => s.isPersonal))) {
    final ownerId = ref.watch(_personalOwnerIdProvider);
    if (ownerId != null) return 'profile:$ownerId';
  }
  final pins = ref.watch(pinsConfiguredProvider);
  if (pins.hasValue && pins.requireValue != true) {
    final adult = people.where(_isAdult).firstOrNull;
    return adult == null ? null : 'profile:${adult.id}';
  }
  return null;
});

/// Runs the grown-up gate: returns true at once when open, otherwise shows
/// the PIN pad and returns whether it was unlocked.
Future<bool> ensureGrownUp(BuildContext context, WidgetRef ref, {String? reason}) async {
  final c = ref.read(grownUpProvider.notifier);
  if (c.isOpen) {
    c.touch();
    return true;
  }
  final ok = await showDSheet<bool>(
    context,
    title: 'Grown-up mode',
    id: 'grownup.sheet',
    builder: (context) => _PinSheet(reason: reason),
  );
  return ok ?? false;
}

class _PinSheet extends ConsumerWidget {
  const _PinSheet({this.reason});
  final String? reason;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final s = ref.watch(grownUpProvider);
    return Padding(
      padding: EdgeInsets.only(bottom: t.space.lg),
      child: Center(
        child: DPinPad(
          title: '🔒',
          subtitle: reason ?? 'Enter a grown-up PIN',
          minLength: 4,
          maxLength: 6,
          lockedUntil: s.lockedUntilMs > 0 ? DateTime.fromMillisecondsSinceEpoch(s.lockedUntilMs) : null,
          onSubmit: (pin) async {
            final ok = await ref.read(grownUpProvider.notifier).unlock(pin);
            if (ok && context.mounted) Navigator.of(context).pop(true);
            return ok;
          },
        ),
      ),
    );
  }
}
