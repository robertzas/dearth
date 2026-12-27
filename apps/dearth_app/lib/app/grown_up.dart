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

class GrownUpController extends Notifier<GrownUpState> {
  static const unlockFor = Duration(minutes: 2);
  static const maxFailures = 5;
  static const lockout = Duration(seconds: 30);
  static const _lockoutKey = 'grownup.lockout';
  Timer? _relock;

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
    if (s.isPersonal) return true;
    final pins = ref.read(profilesProvider);
    if (!pins.hasValue) return false;
    final hasPin = pins.requireValue.any((p) => _isAdult(p) && p.pinHash != null && p.pinHash!.isNotEmpty);
    if (!hasPin) return true;
    return state.unlockedAt(_now);
  }

  Future<void> _restoreLockout() async {
    final db = ref.read(dbProvider);
    final raw = await db.kvGet(_lockoutKey);
    if (raw == null) return;
    try {
      final j = jsonDecode(raw) as Map<String, Object?>;
      final failures = (j['failures'] as num?)?.toInt() ?? 0;
      final lockedUntilMs = (j['lockedUntilMs'] as num?)?.toInt() ?? 0;
      // Only restore while nothing has happened in this process yet.
      if (state.profileId == null && state.unlockedAt(_now) == false && state.lockedUntilMs <= _now) {
        state = GrownUpState(failures: failures, lockedUntilMs: lockedUntilMs > _now ? lockedUntilMs : 0);
      }
    } on Object {
      // Corrupt lockout record: start clean.
    }
  }

  Future<void> _saveLockout() async {
    try {
      await ref.read(dbProvider).kvSet(_lockoutKey, jsonEncode({'failures': state.failures, 'lockedUntilMs': state.lockedUntilMs}));
    } on Object {
      // Lockout persistence is best-effort; memory still enforces it.
    }
  }

  /// Verifies [pin] against every adult's hash. Returns success. Reads the
  /// hashes directly from the database so a paused/empty provider can never
  /// skip the check (SEC-2).
  Future<bool> unlock(String pin) async {
    if (state.lockedUntilMs > _now) return false;
    final db = ref.read(dbProvider);
    final rows = await (db.select(db.profiles)..where((p) => p.deleted.equals(false))..where((p) => p.archived.equals(false))).get();
    final adults = rows.where(_isAdult).where((p) => p.pinHash != null && p.pinHash!.isNotEmpty).toList();
    // Kid-room snapshots strip pin_hash (SEC-3): those devices rely on the
    // Hub to verify the PIN and mint a proof. A device with local hashes still
    // gets a proof when it can reach the Hub (SEC-1).
    String? match;
    if (adults.isNotEmpty) {
      // Off the UI isolate where available: PBKDF2 takes ~200 ms on T1.
      match = await compute(_findMatch, (pin, [for (final p in adults) (p.id, p.pinHash!)]));
    }
    String? proof;
    String? proofProfile;
    final api = ref.read(hubApiProvider);
    final session = ref.read(sessionProvider);
    if (api != null && session.isHub) {
      if (match != null || adults.isEmpty) {
        try {
          final r = await api.unlockGrownUp(pin);
          proof = r.proof;
          proofProfile = r.profileId;
        } on HubApiException catch (e) {
          if (e.status == 403 || e.status == 400 || e.status == 429) {
            match = null;
          } else if (adults.isEmpty) {
            // Kid-room devices have no local verifier: fail closed offline.
            match = null;
          }
        }
      }
    }
    final granted = adults.isEmpty ? proofProfile : (proofProfile ?? match);
    if (granted == null && match == null) {
      final failures = state.failures + 1;
      state = GrownUpState(
        failures: failures >= maxFailures ? 0 : failures,
        lockedUntilMs: failures >= maxFailures ? _now + lockout.inMilliseconds : 0,
      );
      await _saveLockout();
      return false;
    }
    final until = proof != null && proofProfile != null ? _now + unlockFor.inMilliseconds : _now + unlockFor.inMilliseconds;
    state = GrownUpState(profileId: granted ?? match, proof: proof, untilMs: until);
    await _saveLockout();
    _scheduleRelock();
    return true;
  }

  static String? _findMatch((String, List<(String, String)>) args) {
    final (pin, hashes) = args;
    for (final (id, hash) in hashes) {
      if (verifyPin(pin, hash)) return id;
    }
    return null;
  }

  /// Extends the unlock window on activity while unlocked.
  void touch() {
    if (!state.unlockedAt(_now)) return;
    state = GrownUpState(profileId: state.profileId, proof: state.proof, untilMs: _now + unlockFor.inMilliseconds);
    _scheduleRelock();
  }

  void lock() {
    _relock?.cancel();
    state = const GrownUpState();
  }

  void _scheduleRelock() {
    _relock?.cancel();
    final remaining = state.untilMs - _now;
    if (remaining <= 0) return;
    _relock = Timer(Duration(milliseconds: remaining), lock);
  }
}

bool _isAdult(Profile p) => p.role == ProfileRole.adult || p.role == ProfileRole.caregiver;

final grownUpProvider = NotifierProvider<GrownUpController, GrownUpState>(GrownUpController.new);

/// Whether any adult has a PIN, as a tri-state: loading/error must never be
/// read as "no PINs configured" (SEC-2/ARCH-1).
final pinsConfiguredProvider = Provider<AsyncValue<bool>>((ref) {
  return ref.watch(profilesProvider).whenData((list) => list.any((p) => _isAdult(p) && p.pinHash != null && p.pinHash!.isNotEmpty));
});

/// Reactive gate state used by screens: false while profiles are loading or
/// errored, true only on a personal device or when loaded with no adult PIN,
/// else whether a grown-up has unlocked.
final grownUpOpenProvider = Provider<bool>((ref) {
  if (ref.watch(deviceSettingsProvider.select((s) => s.isPersonal))) return true;
  final pins = ref.watch(pinsConfiguredProvider);
  if (!pins.hasValue) return false;
  if (pins.requireValue != true) return true;
  final s = ref.watch(grownUpProvider);
  return s.unlockedAt(ref.watch(appClockProvider).nowMs());
});

/// Lock indicator state for the shell (null = loaded and no PINs configured;
/// false while loading/errored so controls fail closed).
final grownUpUnlockedProvider = Provider<bool?>((ref) {
  if (ref.watch(deviceSettingsProvider.select((s) => s.isPersonal))) return true;
  final pins = ref.watch(pinsConfiguredProvider);
  if (!pins.hasValue) return false;
  if (pins.requireValue != true) return null;
  final s = ref.watch(grownUpProvider);
  return s.unlockedAt(ref.watch(appClockProvider).nowMs());
});

/// The actor for gated ops: the unlocked adult, else the device owner on a
/// personal device (only when that owner is an adult), else the first adult
/// when PINs are loaded and none exist. Unknown state returns null.
final grownUpActorProvider = Provider<String?>((ref) {
  final s = ref.watch(grownUpProvider);
  if (s.profileId != null) return 'profile:${s.profileId}${s.proof == null ? '' : '#${s.proof}'}';
  final people = ref.watch(profilesProvider).value ?? const <Profile>[];
  final device = ref.watch(thisDeviceProvider).value;
  if (ref.watch(deviceSettingsProvider.select((s) => s.isPersonal)) && device?.ownerProfileId != null) {
    final owner = people.where((p) => p.id == device!.ownerProfileId && _isAdult(p)).firstOrNull;
    if (owner != null) return 'profile:${owner.id}';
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
