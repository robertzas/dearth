import 'dart:async';
import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:drift/drift.dart' show OrderingTerm;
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
  const GrownUpState({this.profileId, this.proof, this.untilMs = 0, this.failures = 0, this.lockedUntilMs = 0, this.pinResetRequired = false, this.awaitingPinRefresh = false});

  /// The adult who unlocked (stamped as the actor on gated ops).
  final String? profileId;

  /// Hub-minted proof (SEC-1), carried in the op actor for non-admin devices.
  final String? proof;
  final int untilMs;
  final int failures;
  final int lockedUntilMs;

  /// After a Solo restore stripped PIN hashes, grown-up mode stays closed
  /// until an adult sets a fresh PIN (OPS-9).
  final bool pinResetRequired;

  /// Set for the instant after [GrownUpController.setNewPinAfterRestore] wrote
  /// the PIN until the profiles stream reflects it: keeps the no-PIN policy
  /// from opening the gate in between.
  final bool awaitingPinRefresh;

  bool unlockedAt(int nowMs) => !pinResetRequired && profileId != null && untilMs > nowMs;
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

String _hashPinDefault(String pin) => hashPin(pin);

class GrownUpController extends Notifier<GrownUpState> {
  static const unlockFor = Duration(minutes: 2);
  static const maxFailures = 5;
  static const lockout = Duration(seconds: 30);

  /// Local proof deadlines close slightly before the Hub proof expires so a
  /// fast local clock cannot submit an op the Hub already considers expired.
  static const proofSafetyMargin = Duration(seconds: 1);
  static const _lockoutKey = 'grownup.lockout';
  static const _pinResetKey = 'grownup.pinResetRequired';
  Timer? _relock;
  int _revision = 0;
  bool _policyLoaded = false;
  bool _pinResetExplicit = false;
  bool _pinResetValue = false;
  late Future<void> _policyReady;

  @override
  GrownUpState build() {
    // Keep profiles alive even on screens with no family widget (a Toybox
    // game, a phone without Home): a paused provider must not look like "no
    // PINs configured" and fail open (SEC-2/ARCH-1).
    ref.listen(profilesProvider, (_, next) {
      if (!next.hasValue) return;
      if (state.awaitingPinRefresh) {
        if (next.requireValue.any((p) => _isAdult(p) && p.pinHash != null && p.pinHash!.trim().isNotEmpty)) {
          _revision++;
          state = const GrownUpState();
        }
        return;
      }
      final id = state.profileId;
      // A deleted/archived/demoted adult (e.g. a Solo restore removed the
      // onboarding placeholder) must not keep a stale unlocked actor.
      if (id != null && !_isActiveAdult(next.requireValue, id)) lock();
    });
    ref.onDispose(() => _relock?.cancel());
    // Fail closed while the persisted policy is loading: pinResetRequired
    // defaults to true until kv says otherwise.
    _policyReady = _restorePolicy();
    return const GrownUpState(pinResetRequired: true);
  }

  int get _now => ref.read(appClockProvider).nowMs();

  /// Whether adult actions are allowed right now without a prompt. Unknown
  /// (loading/error) profile state fails closed.
  bool get isOpen {
    if (!_policyLoaded || state.pinResetRequired || state.awaitingPinRefresh) return false;
    if (ref.read(_hiddenPinHashesProvider)) {
      // Kid-room/custom: hashes are withheld, so a PIN is required and a
      // Hub-minted proof is the only way to open the gate (SEC-2/SEC-3).
      return _liveUnlocked(requireProof: true);
    }
    final pins = ref.read(profilesProvider);
    if (!pins.hasValue) return false;
    if (!_hasAdultPin(pins.requireValue)) return true;
    return _liveUnlocked(requireProof: false);
  }

  bool _liveUnlocked({required bool requireProof}) {
    final s = state;
    final now = _now;
    if (!s.unlockedAt(now)) return false;
    if (requireProof && s.proof == null) return false;
    final profiles = ref.read(profilesProvider);
    if (!profiles.hasValue) return false;
    return _isActiveAdult(profiles.requireValue, s.profileId);
  }

  Future<void> _restorePolicy() async {
    if (!ref.mounted) return;
    final epoch = _revision;
    final db = ref.read(dbProvider);
    Map<String, String> raw;
    try {
      raw = await db.kvGetAll(const [_pinResetKey, _lockoutKey]);
    } on Object {
      // Unreadable policy storage fails closed: keep pinResetRequired true.
      if (!ref.mounted) return;
      _policyLoaded = true;
      _revision++;
      state = GrownUpState(pinResetRequired: true, failures: state.failures, lockedUntilMs: state.lockedUntilMs);
      return;
    }
    if (!ref.mounted) return;
    final required = raw[_pinResetKey] == '1' || raw[_pinResetKey] == 'true';
    if (_revision != epoch) {
      // Something changed while loading (e.g. requirePinReset or a completed
      // PIN reset); its explicit value wins over the older stored record.
      _policyLoaded = true;
      final nextRequired = _pinResetExplicit ? _pinResetValue : (required || state.pinResetRequired);
      state = GrownUpState(
        profileId: state.profileId,
        proof: state.proof,
        untilMs: state.untilMs,
        failures: state.failures,
        lockedUntilMs: state.lockedUntilMs,
        pinResetRequired: nextRequired,
      );
      return;
    }
    var failures = 0;
    var lockedUntilMs = 0;
    final lockRaw = raw[_lockoutKey];
    if (lockRaw != null) {
      try {
        final j = jsonDecode(lockRaw) as Map<String, Object?>;
        failures = (j['failures'] as num?)?.toInt() ?? 0;
        lockedUntilMs = (j['lockedUntilMs'] as num?)?.toInt() ?? 0;
      } on Object {
        // Corrupt lockout record: start clean.
      }
    }
    final now = _now;
    final nextLocked = lockedUntilMs > now ? lockedUntilMs : 0;
    _revision++;
    _policyLoaded = true;
    state = GrownUpState(pinResetRequired: _pinResetExplicit ? _pinResetValue : required, failures: failures, lockedUntilMs: nextLocked);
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
    state = GrownUpState(failures: nextFailures, lockedUntilMs: lockUntil, pinResetRequired: state.pinResetRequired, awaitingPinRefresh: state.awaitingPinRefresh);
    await _saveLockout(failures: nextFailures, lockedUntilMs: lockUntil);
    return false;
  }

  static bool _validPinFormat(String pin) => RegExp(r'^\d{4,6}$').hasMatch(pin);

  /// Requires an adult to set a new PIN before grown-up mode can open again
  /// (OPS-9: Solo restore strips every PIN hash). Clears any unlocked actor
  /// and its timer, and persists the flag across restarts.
  Future<void> requirePinReset() async {
    _revision++;
    _pinResetExplicit = true;
    _pinResetValue = true;
    _relock?.cancel();
    state = const GrownUpState(pinResetRequired: true);
    try {
      await ref.read(dbProvider).kvSet(_pinResetKey, '1');
    } on Object {
      // Memory still enforces the gate; persistence is best effort.
    }
  }

  /// Sets a fresh PIN for the first active adult after a restore and clears
  /// [GrownUpState.pinResetRequired]. Returns false for an invalid PIN or
  /// when the restored household has no active adult profile.
  Future<bool> setNewPinAfterRestore(String pin) async {
    if (!_validPinFormat(pin)) return false;
    final db = ref.read(dbProvider);
    final rows = await (db.select(db.profiles)
          ..where((p) => p.deleted.equals(false))
          ..where((p) => p.archived.equals(false))
          ..orderBy([(p) => OrderingTerm.asc(p.sortKey), (p) => OrderingTerm.asc(p.name)]))
        .get();
    if (!ref.mounted) return false;
    final adult = rows.where(_isAdult).firstOrNull;
    if (adult == null) return false;
    final hash = await compute(_hashPinDefault, pin);
    if (!ref.mounted) return false;
    try {
      final writer = DataWriter(
        ref.read(mutatorProvider),
        () {
          if (!ref.mounted) return;
          if (ref.read(sessionProvider).isHub) ref.read(syncClientProvider)?.kick();
        },
        () => 'profile:${adult.id}',
      );
      await writer.upsert('profiles', adult.id, {'pin_hash': hash});
    } on Object {
      return false;
    }
    try {
      await db.kvDelete(_pinResetKey);
    } on Object {
      return false;
    }
    if (!ref.mounted) return true;
    _revision++;
    _pinResetExplicit = true;
    _pinResetValue = false;
    _relock?.cancel();
    _policyLoaded = true;
    final profiles = ref.read(profilesProvider);
    final reflected = profiles.hasValue && profiles.requireValue.any((p) => _isAdult(p) && p.pinHash != null && p.pinHash!.trim().isNotEmpty);
    state = GrownUpState(awaitingPinRefresh: !reflected);
    return true;
  }

  /// Verifies [pin] against every adult's hash. Returns success. Reads the
  /// hashes directly from the database so a paused/empty provider can never
  /// skip the check (SEC-2). On a Hub display it obtains a device-bound proof
  /// (SEC-1); without one, a non-admin device fails closed for actors whose
  /// authority requires a proof.
  Future<bool> unlock(String pin) async {
    await _policyReady;
    if (!ref.mounted) return false;
    if (!_policyLoaded || state.pinResetRequired) return false;
    if (state.lockedUntilMs > _now) return false;
    if (state.profileId != null && !state.unlockedAt(_now)) lock();
    if (!_validPinFormat(pin)) return _recordFailure();
    final restricted = ref.read(_hiddenPinHashesProvider);
    final session = ref.read(sessionProvider);
    final paired = session.isHub;
    final api = ref.read(hubApiProvider);
    final onHub = api != null && paired;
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
    var proofTtlMs = null as int?;
    var hubUnavailable = paired && api == null;
    if (onHub && (restricted || match != null || adults.isEmpty)) {
      try {
        final r = await api.unlockGrownUp(pin);
        if (!ref.mounted) return false;
        proof = r.proof;
        proofProfile = r.profileId;
        proofTtlMs = r.ttlMs;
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
        // actor needs no proof (admin device, no adult PINs).
        if (!_actorWithoutProofAllowed(profileId: granted, rows: rows, admin: session.admin)) {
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
    final int until;
    if (proof != null) {
      // Proof deadlines are relative to the Hub's clock (SEC-1): convert the
      // Hub's TTL to a local deadline so device/Hub clock skew cannot reject a
      // valid proof or keep the local gate open past Hub expiry. Bound to
      // unlockFor and close slightly early.
      final ttlMs = proofTtlMs ?? unlockFor.inMilliseconds;
      final capped = ttlMs < unlockFor.inMilliseconds ? ttlMs : unlockFor.inMilliseconds;
      final remaining = capped - proofSafetyMargin.inMilliseconds;
      if (remaining <= 0) return false;
      until = now + remaining;
    } else {
      until = now + unlockFor.inMilliseconds;
    }
    _revision++;
    state = GrownUpState(profileId: granted, proof: proof, untilMs: until);
    await _saveLockout(failures: 0, lockedUntilMs: 0);
    if (!ref.mounted) return false;
    _scheduleRelock();
    return true;
  }

  bool _actorWithoutProofAllowed({required String profileId, required List<Profile> rows, required bool admin}) {
    if (admin) return true;
    final actor = rows.where((p) => p.id == profileId && _isAdult(p)).firstOrNull;
    if (actor == null) return false;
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
    if (!_policyLoaded || state.pinResetRequired || state.awaitingPinRefresh) return;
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
    state = GrownUpState(pinResetRequired: state.pinResetRequired, awaitingPinRefresh: state.awaitingPinRefresh);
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

bool _isActiveAdult(Iterable<Profile> people, String? id) => id != null && people.any((p) => p.id == id && _isAdult(p));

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
/// errored, true when loaded with no adult PIN (unless a PIN reset is
/// required), else whether a grown-up has unlocked an active adult.
final grownUpOpenProvider = Provider<bool>((ref) {
  final s = ref.watch(grownUpProvider);
  if (s.pinResetRequired || s.awaitingPinRefresh) return false;
  final now = ref.watch(appClockProvider).nowMs();
  final profiles = ref.watch(profilesProvider);
  if (ref.watch(_hiddenPinHashesProvider)) {
    if (!s.unlockedAt(now) || s.proof == null) return false;
    return profiles.hasValue && _isActiveAdult(profiles.requireValue, s.profileId);
  }
  final pins = ref.watch(pinsConfiguredProvider);
  if (!pins.hasValue) return false;
  if (pins.requireValue != true) return true;
  if (!s.unlockedAt(now)) return false;
  return profiles.hasValue && _isActiveAdult(profiles.requireValue, s.profileId);
});

/// Lock indicator state for the shell (null = loaded and no PINs configured;
/// false while loading/errored or when a PIN reset is required, so controls
/// fail closed).
final grownUpUnlockedProvider = Provider<bool?>((ref) {
  final s = ref.watch(grownUpProvider);
  if (s.pinResetRequired || s.awaitingPinRefresh) return false;
  final now = ref.watch(appClockProvider).nowMs();
  final profiles = ref.watch(profilesProvider);
  if (ref.watch(_hiddenPinHashesProvider)) {
    if (!s.unlockedAt(now) || s.proof == null) return false;
    return profiles.hasValue && _isActiveAdult(profiles.requireValue, s.profileId);
  }
  final pins = ref.watch(pinsConfiguredProvider);
  if (!pins.hasValue) return false;
  if (pins.requireValue != true) return null;
  if (!s.unlockedAt(now)) return false;
  return profiles.hasValue && _isActiveAdult(profiles.requireValue, s.profileId);
});

/// The actor for gated ops: the unlocked adult (with its Hub proof when one
/// was minted), else the first adult when PINs are loaded and none exist.
/// Unknown state, a stale/deleted unlocked profile, a required PIN reset and
/// kid-room/custom without a proof return null.
final grownUpActorProvider = Provider<String?>((ref) {
  final s = ref.watch(grownUpProvider);
  if (s.pinResetRequired || s.awaitingPinRefresh) return null;
  final now = ref.watch(appClockProvider).nowMs();
  final profiles = ref.watch(profilesProvider);
  final restricted = ref.watch(_hiddenPinHashesProvider);
  if (s.unlockedAt(now) && s.profileId != null && (!restricted || s.proof != null)) {
    if (profiles.hasValue && _isActiveAdult(profiles.requireValue, s.profileId)) {
      return 'profile:${s.profileId}${s.proof == null ? '' : '#${s.proof}'}';
    }
  }
  if (restricted) return null;
  final people = profiles.value ?? const <Profile>[];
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
