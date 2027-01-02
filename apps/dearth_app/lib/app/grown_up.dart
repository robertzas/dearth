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
import 'display_state.dart';

/// Grown-up mode (SPEC §9.3): adult actions on shared displays need a PIN,
/// relock after 2 minutes idle, and show a visible lock state.
@immutable
class GrownUpState {
  const GrownUpState({this.profileId, this.proof, this.untilMs = 0, this.failures = 0, this.lockedUntilMs = 0, this.pinResetRequired = false, this.pinResetConfirmed = false, this.pinResetSyncPending = false, this.restoreInProgress = false, this.awaitingPinRefresh = false, this.policyLoaded = false, this.policyError = false});

  /// The adult who unlocked (stamped as the actor on gated ops).
  final String? profileId;

  /// Hub-minted proof (SEC-1), carried in the op actor for non-admin devices.
  final String? proof;
  final int untilMs;
  final int failures;
  final int lockedUntilMs;

  /// After a Solo restore stripped PIN hashes, grown-up mode stays closed
  /// until an adult sets a fresh PIN (OPS-9). True only when persisted by an
  /// explicit restore ([GrownUpController.requirePinReset]) or read from
  /// storage, never as a loading/error sentinel.
  final bool pinResetRequired;

  /// True when the reset came from a Hub restore that this device confirmed
  /// (and persisted after the local replica caught up). A confirmed restore
  /// never offers the "use the existing PIN" shortcut, even if the local
  /// replica still holds the pre-restore placeholder row for a moment.
  final bool pinResetConfirmed;

  /// A restore reset needs the authoritative Hub replica checked before it
  /// can show the new-PIN pad or trust an existing local PIN (SEC-1/OPS-9).
  /// Fail-closed until [GrownUpController.retryPolicy] reconciles.
  final bool pinResetSyncPending;

  /// Set while a Solo restore is replacing the local replica, before the
  /// reset flag is armed in memory: keeps every gate closed so a restored
  /// PIN-less snapshot cannot open Settings in the sync window.
  final bool restoreInProgress;

  /// Set for the instant after [GrownUpController.setNewPinAfterRestore] wrote
  /// the PIN until the profiles stream reflects it: keeps the no-PIN policy
  /// from opening the gate in between.
  final bool awaitingPinRefresh;

  /// Whether the persisted policy (restore flag and lockout) has been read,
  /// or resolved by an explicit runtime action. While false, the gate fails
  /// closed and the restore PIN panel must not be shown.
  final bool policyLoaded;

  /// The persisted policy (restore flag/lockout) could not be read. Unknown
  /// policy fails closed until [GrownUpController.retryPolicy] succeeds.
  final bool policyError;

  bool unlockedAt(int nowMs) => policyLoaded && !policyError && !pinResetRequired && !restoreInProgress && profileId != null && untilMs > nowMs;
}

/// Whether this paired Hub display's role has PIN hashes withheld (SEC-3):
/// kid-room and custom devices never receive `profiles.pin_hash`. Their lack
/// of hashes says nothing about whether the household has a PIN, so the gate
/// treats a PIN as required and verifies it only through the Hub.
final pinHashesHiddenProvider = Provider<bool>((ref) {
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
  static const _pinResetConfirmedKey = 'grownup.pinResetConfirmed';
  Timer? _relock;
  int _revision = 0;
  int _pinResetEpoch = 0;
  int _policyLoadId = 0;
  bool _policyLoaded = false;
  bool _policyError = false;
  bool _pinResetExplicit = false;
  bool _pinResetValue = false;
  bool _pinResetConfirmedExplicit = false;
  bool _pinResetConfirmedValue = false;
  Future<void>? _policyRetry;
  String? _lastUnlockError;
  late Future<void> _policyReady;

  /// Why the last [unlock] failed, when it was not a wrong PIN (e.g. the Hub
  /// could not be reached); null for a wrong PIN or after success.
  String? get unlockError => _lastUnlockError;

  static const _hubUnreachableMessage = 'Couldn’t reach the Hub to check your PIN. Check that the Hub is running and try again.';
  static const _oldHubRestrictedMessage = 'Update the Hub to open grown-up mode on this display.';

  /// Completes when the persisted policy restore has settled (success or an
  /// error state that fails closed). Gate callers that are the first reader
  /// of this provider await it before deciding to show a PIN pad.
  Future<void> get ready => _policyReady;

  bool get policyLoaded => _policyLoaded;

  /// Clears every session-scoped unlock, proof, lockout and policy override
  /// without reading storage. Gates fail closed until [resetForSession]
  /// reloads the new session's persisted policy.
  void clearState() {
    _revision++;
    _pinResetEpoch++;
    _policyLoadId++;
    _relock?.cancel();
    _relock = null;
    _policyRetry = null;
    _policyLoaded = false;
    _policyError = false;
    _pinResetExplicit = false;
    _pinResetValue = false;
    _pinResetConfirmedExplicit = false;
    _pinResetConfirmedValue = false;
    _lastUnlockError = null;
    state = const GrownUpState();
  }

  /// Drops the old household's grown-up authority and reloads the persisted
  /// policy of the current replica (session wipe/switch/reset, pairing,
  /// moves). A reused profile id in a new household must never inherit an
  /// unlock, proof, lockout or PIN-reset flag (SPEC §9.3, SEC-1/SEC-2).
  Future<void> resetForSession() {
    clearState();
    final ready = _restorePolicy();
    _policyReady = ready;
    return ready;
  }

  Future<void> _onSessionReset() => resetForSession();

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
          state = const GrownUpState(policyLoaded: true);
        }
        return;
      }
      final id = state.profileId;
      // A deleted/archived/demoted adult (e.g. a Solo restore removed the
      // onboarding placeholder) must not keep a stale unlocked actor.
      if (id != null && !_isActiveAdult(next.requireValue, id)) lock();
    });
    // Privacy mode and Toddler lock are kid surfaces: entering either (from
    // this device or a synced toddlerLock row) clears any cached grown-up
    // unlock so a child can't exit without a fresh PIN (FR-DSP-01, SPEC §9.3).
    ref.listen(deviceSettingsProvider.select((s) => s.toddlerLock), (_, locked) {
      if (locked) lock();
    });
    ref.listen(displayProvider.select((d) => d.privacy || d.mode == DisplayMode.privacy), (_, private) {
      if (private) lock();
    });
    final hooks = ref.read(sessionResetHooksProvider);
    final onSessionReset = _onSessionReset;
    hooks.add(onSessionReset);
    ref.onDispose(() {
      hooks.remove(onSessionReset);
      _relock?.cancel();
    });
    // Unknown policy state fails closed (`isOpen` is false), but is not a
    // confirmed restore: pinResetRequired stays false until kv says so.
    _policyReady = _restorePolicy();
    return const GrownUpState();
  }

  int get _now => ref.read(appClockProvider).nowMs();

  /// Whether adult actions are allowed right now without a prompt. Unknown
  /// (loading/error) policy or profile state fails closed.
  bool get isOpen {
    if (!_policyLoaded || !state.policyLoaded || state.policyError || state.pinResetRequired || state.restoreInProgress || state.awaitingPinRefresh) return false;
    if (ref.read(pinHashesHiddenProvider)) {
      // Kid-room/custom: hashes are withheld, so a PIN is required and a
      // Hub-minted proof is the only way to open the gate (SEC-2/SEC-3).
      return _liveUnlocked(requireProof: true);
    }
    final pins = ref.read(profilesProvider);
    if (!pins.hasValue) return false;
    if (!_hasAdultPin(pins.requireValue)) return true;
    return _liveUnlocked(requireProof: false);
  }

  /// Waits (bounded) for policy and profiles to resolve, then reports whether
  /// grown-up mode is open. A timeout or storage error stays closed. With
  /// [fresh], a cached unlock is cleared first so the caller asks for a new
  /// PIN even inside the two-minute window (a PIN-less household still opens).
  Future<bool> ensureOpen({Duration timeout = const Duration(seconds: 5), bool fresh = false}) async {
    if (!_policyLoaded) {
      try {
        await _policyReady.timeout(timeout);
      } on Object {
        // Unresolved/timed out: fail closed.
      }
    }
    if (!ref.mounted || !_policyLoaded || state.policyError) return false;
    final current = ref.read(profilesProvider);
    if (!current.hasValue && !current.hasError) {
      try {
        await ref.read(profilesProvider.future).timeout(timeout);
      } on Object {
        // No usable profiles: isOpen below fails closed.
      }
    }
    if (!ref.mounted) return false;
    if (fresh) lock();
    if (!isOpen) return false;
    touch();
    return true;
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
    final loadId = ++_policyLoadId;
    bool stale() => !ref.mounted || loadId != _policyLoadId;
    final db = ref.read(dbProvider);
    Map<String, String> raw;
    try {
      raw = await db.kvGetAll(const [_pinResetKey, _lockoutKey, _pinResetConfirmedKey]);
    } on Object {
      if (stale()) return;
      _finishPolicyError(epoch, required: false, confirmed: false);
      return;
    }
    if (stale()) return;
    var required = raw[_pinResetKey] == '1' || raw[_pinResetKey] == 'true';
    var confirmed = raw[_pinResetConfirmedKey] == '1' || raw[_pinResetConfirmedKey] == 'true';
    var syncPending = false;
    try {
      if (_revision != epoch) {
        _finishExplicitPolicy(required: required, confirmed: confirmed);
        return;
      }
      final session = ref.read(sessionProvider);
      // A Solo restore persists the flag immediately before the Hub import. If
      // the process died before the local replica caught up, the stored
      // profiles may still be the old placeholder with its PIN. Verify against
      // the authoritative Hub snapshot before trusting the local rows
      // (SEC-1/OPS-9).
      if (required && session.isSolo) {
        if (!confirmed) {
          final verified = await _refreshSoloReplicaForPolicy();
          if (stale()) return;
          if (_revision != epoch) {
            _finishExplicitPolicy(required: required, confirmed: confirmed);
            return;
          }
          if (!verified) {
            // Policy state cannot be confirmed right now; fail closed with retry.
            _finishPolicyError(epoch, required: required, confirmed: confirmed);
            return;
          }
          final hasPin = await _hasPersistedAdultPin();
          if (stale()) return;
          if (_revision != epoch) {
            _finishExplicitPolicy(required: required, confirmed: confirmed);
            return;
          }
          if (!hasPin) {
            // The Hub's authoritative restored household has no adult PIN: this
            // is a real restore, not a stray flag over an existing PIN.
            confirmed = true;
            _pinResetConfirmedExplicit = true;
            _pinResetConfirmedValue = true;
            try {
              await ref.read(sessionStoreProvider).updateLocalKv({_pinResetConfirmedKey: '1'});
            } on Object {
              // Memory still gates; best effort.
            }
            if (stale()) return;
          }
        } else {
          // A confirmed reset still needs the authoritative Hub replica: it
          // may be the old household with its PIN (ambiguous failure) or a
          // restored PIN-less household (or a crash after writing the fresh
          // PIN before the reset keys were cleaned up). If sync is
          // unavailable, stay locked/reset-required with retry.
          final verified = await _refreshSoloReplicaForPolicy();
          if (stale()) return;
          if (_revision != epoch) {
            _finishExplicitPolicy(required: required, confirmed: confirmed);
            return;
          }
          if (!verified) {
            syncPending = true;
          } else {
            final authoritativeHasPin = await _hasPersistedAdultPin();
            if (stale()) return;
            if (_revision != epoch) {
              _finishExplicitPolicy(required: required, confirmed: confirmed);
              return;
            }
            if (authoritativeHasPin) {
              // A restored household has no PIN hashes. An authoritative
              // adult PIN means the restore did not replace this household
              // or the new PIN committed before the reset cleanup: clear the
              // stale flag and let the normal PIN gate protect Settings.
              required = false;
              confirmed = false;
              _pinResetExplicit = true;
              _pinResetValue = false;
              _pinResetConfirmedExplicit = true;
              _pinResetConfirmedValue = false;
              try {
                await ref.read(sessionStoreProvider).updateLocalKv({_pinResetKey: null, _pinResetConfirmedKey: null});
              } on Object {
                // Memory resolves; a later load re-checks authoritative state.
              }
              if (stale()) return;
              if (_revision != epoch) {
                _finishExplicitPolicy(required: required, confirmed: confirmed);
                return;
              }
            }
          }
        }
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
      _policyError = false;
      state = GrownUpState(
        pinResetRequired: _pinResetExplicit ? _pinResetValue : required,
        pinResetConfirmed: _pinResetConfirmedExplicit ? _pinResetConfirmedValue : confirmed,
        pinResetSyncPending: syncPending,
        failures: failures,
        lockedUntilMs: nextLocked,
        policyLoaded: true,
      );
    } on Object {
      if (stale()) return;
      _finishPolicyError(epoch, required: required, confirmed: confirmed);
    }
  }

  /// Completes a policy load whose explicit runtime value (e.g. a restore
  /// starting while storage was slow) won over the older persisted record.
  void _finishExplicitPolicy({required bool required, required bool confirmed}) {
    _policyLoaded = true;
    _policyError = false;
    state = GrownUpState(
      profileId: state.profileId,
      proof: state.proof,
      untilMs: state.untilMs,
      failures: state.failures,
      lockedUntilMs: state.lockedUntilMs,
      pinResetRequired: _pinResetExplicit ? _pinResetValue : required,
      pinResetConfirmed: _pinResetConfirmedExplicit ? _pinResetConfirmedValue : confirmed,
      awaitingPinRefresh: state.awaitingPinRefresh,
      restoreInProgress: state.restoreInProgress,
      policyLoaded: true,
    );
  }

  /// Fails closed and exposes the retry path: unknown/unverifiable policy is
  /// never treated as open or as a confirmed PIN-less restore (SEC-2/OPS-9).
  void _finishPolicyError(int epoch, {required bool required, required bool confirmed}) {
    _policyLoaded = true;
    if (_revision != epoch && _pinResetExplicit) {
      _policyError = false;
      state = GrownUpState(
        profileId: state.profileId,
        proof: state.proof,
        untilMs: state.untilMs,
        failures: state.failures,
        lockedUntilMs: state.lockedUntilMs,
        pinResetRequired: _pinResetValue,
        pinResetConfirmed: _pinResetConfirmedExplicit ? _pinResetConfirmedValue : false,
        awaitingPinRefresh: state.awaitingPinRefresh,
        restoreInProgress: state.restoreInProgress,
        policyLoaded: true,
      );
      return;
    }
    _policyError = true;
    _revision++;
    state = GrownUpState(
      failures: state.failures,
      lockedUntilMs: state.lockedUntilMs,
      pinResetRequired: _pinResetExplicit ? _pinResetValue : required,
      pinResetConfirmed: _pinResetConfirmedExplicit ? _pinResetConfirmedValue : confirmed,
      awaitingPinRefresh: state.awaitingPinRefresh,
      restoreInProgress: state.restoreInProgress,
      policyLoaded: true,
      policyError: true,
    );
  }

  Future<void> retryPolicy() {
    final active = _policyRetry;
    if (active != null) return active;
    final run = _runPolicyRetry();
    _policyRetry = run;
    unawaited(run.whenComplete(() {
      if (identical(_policyRetry, run)) _policyRetry = null;
    }));
    return run;
  }

  Future<void> _runPolicyRetry() async {
    if (!ref.mounted) return;
    _revision++;
    _policyLoaded = false;
    _policyError = false;
    state = GrownUpState(
      profileId: state.profileId,
      proof: state.proof,
      untilMs: state.untilMs,
      failures: state.failures,
      lockedUntilMs: state.lockedUntilMs,
      pinResetRequired: state.pinResetRequired,
      pinResetConfirmed: state.pinResetConfirmed,
      pinResetSyncPending: state.pinResetSyncPending,
      restoreInProgress: state.restoreInProgress,
      awaitingPinRefresh: state.awaitingPinRefresh,
    );
    _policyReady = _restorePolicy();
    try {
      await _policyReady;
    } on Object {
      // _restorePolicy itself fails closed; never let a retry throw out.
    }
  }

  /// Brings the local replica up to the built-in Hub before a Solo restore
  /// policy result is trusted. Returns false when the Hub/snapshot is not
  /// available (the caller fails closed with retry).
  Future<bool> _refreshSoloReplicaForPolicy() async {
    var client = ref.read(syncClientProvider);
    if (client == null) {
      try {
        final hub = await ref.read(builtInHubProvider.future).timeout(const Duration(seconds: 5));
        if (hub == null) return false;
      } on Object {
        return false;
      }
      if (!ref.mounted) return false;
      client = ref.read(syncClientProvider);
    }
    if (client == null) return false;
    return client.refreshFromHub(timeout: const Duration(seconds: 8));
  }

  Future<bool> _hasPersistedAdultPin() async {
    final db = ref.read(dbProvider);
    final rows = await (db.select(db.profiles)..where((p) => p.deleted.equals(false))..where((p) => p.archived.equals(false))).get();
    return rows.any((p) => _isAdult(p) && p.pinHash != null && p.pinHash!.trim().isNotEmpty);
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
    state = GrownUpState(failures: nextFailures, lockedUntilMs: lockUntil, pinResetRequired: state.pinResetRequired, pinResetConfirmed: state.pinResetConfirmed, pinResetSyncPending: state.pinResetSyncPending, restoreInProgress: state.restoreInProgress, awaitingPinRefresh: state.awaitingPinRefresh, policyLoaded: state.policyLoaded, policyError: state.policyError);
    await _saveLockout(failures: nextFailures, lockedUntilMs: lockUntil);
    return false;
  }

  static bool _validPinFormat(String pin) => RegExp(r'^\d{4,6}$').hasMatch(pin);

  /// Latches the grown-up gate closed while a restore replaces the local
  /// replica (before the persisted reset flag is armed in memory). Every gate
  /// reader fails closed until [requirePinReset], [clearPinResetRequired] or
  /// [endRestore] clears it (SEC-1/OPS-9).
  void beginRestore() {
    _revision++;
    _relock?.cancel();
    state = GrownUpState(
      failures: state.failures,
      lockedUntilMs: state.lockedUntilMs,
      pinResetRequired: state.pinResetRequired,
      pinResetConfirmed: state.pinResetConfirmed,
      pinResetSyncPending: state.pinResetSyncPending,
      awaitingPinRefresh: state.awaitingPinRefresh,
      restoreInProgress: true,
      policyLoaded: state.policyLoaded,
      policyError: state.policyError,
    );
  }

  /// Clears the transient restore latch without changing persisted flags (for
  /// a recovery-scoped restore that failed before committing anything).
  void endRestore() {
    if (!state.restoreInProgress) return;
    _revision++;
    state = GrownUpState(
      profileId: state.profileId,
      proof: state.proof,
      untilMs: state.untilMs,
      failures: state.failures,
      lockedUntilMs: state.lockedUntilMs,
      pinResetRequired: state.pinResetRequired,
      pinResetConfirmed: state.pinResetConfirmed,
      pinResetSyncPending: state.pinResetSyncPending,
      awaitingPinRefresh: state.awaitingPinRefresh,
      policyLoaded: state.policyLoaded,
      policyError: state.policyError,
    );
  }

  /// Requires an adult to set a new PIN before grown-up mode can open again
  /// (OPS-9: Solo restore strips every PIN hash). Clears any unlocked actor
  /// and its timer, and persists the flag across restarts. [restoreConfirmed]
  /// marks a reset that came from an actual restore so the panel never offers
  /// the existing-PIN shortcut over a stale placeholder row. [syncPending]
  /// keeps the panel fail-closed until the authoritative replica can be read.
  Future<void> requirePinReset({bool restoreConfirmed = false, bool syncPending = false}) async {
    _revision++;
    _pinResetEpoch++;
    _pinResetExplicit = true;
    _pinResetValue = true;
    _pinResetConfirmedExplicit = true;
    _pinResetConfirmedValue = restoreConfirmed;
    _relock?.cancel();
    _policyLoaded = true;
    _policyError = false;
    state = GrownUpState(pinResetRequired: true, pinResetConfirmed: restoreConfirmed, pinResetSyncPending: syncPending, policyLoaded: true);
    try {
      await ref.read(sessionStoreProvider).updateLocalKv({
        _pinResetKey: '1',
        _pinResetConfirmedKey: restoreConfirmed ? '1' : null,
      });
    } on Object {
      // Memory still enforces the gate; persistence is best effort.
    }
  }

  /// Clears a required restore PIN reset when the restore failed before it
  /// changed the household (OPS-9 rollback), both in memory and in kv.
  Future<void> clearPinResetRequired() async {
    _revision++;
    _pinResetEpoch++;
    _pinResetExplicit = true;
    _pinResetValue = false;
    _pinResetConfirmedExplicit = true;
    _pinResetConfirmedValue = false;
    try {
      await ref.read(sessionStoreProvider).updateLocalKv({_pinResetKey: null, _pinResetConfirmedKey: null});
    } on Object {
      // Memory still clears the gate; persistence is best effort.
    }
    if (!ref.mounted) return;
    _policyLoaded = true;
    _policyError = false;
    state = GrownUpState(
      profileId: state.profileId,
      proof: state.proof,
      untilMs: state.untilMs,
      failures: state.failures,
      lockedUntilMs: state.lockedUntilMs,
      awaitingPinRefresh: state.awaitingPinRefresh,
      policyLoaded: true,
    );
  }

  /// Sets a fresh PIN for the first active adult after a restore and clears
  /// [GrownUpState.pinResetRequired]. Returns false for an invalid PIN, when
  /// no restore PIN reset is confirmed, when the household has no active
  /// adult, or when an active adult already has a PIN (never overwrite an
  /// existing PIN without proof).
  Future<bool> setNewPinAfterRestore(String pin) async {
    if (!ref.mounted || !_policyLoaded || _policyError || !state.policyLoaded || state.policyError || !state.pinResetRequired || state.restoreInProgress) return false;
    if (!_validPinFormat(pin)) return false;
    final resetEpoch = _pinResetEpoch;
    final db = ref.read(dbProvider);
    final session = ref.read(sessionProvider);
    if (session.isHub) {
      final client = ref.read(syncClientProvider);
      // The stale local replica may still hold the pre-restore placeholder
      // adult with its old PIN. Wait for the authoritative Hub snapshot so
      // the new PIN lands on the restored adult (OPS-9/SEC-1). Without sync
      // we cannot know which adult is authoritative, so fail closed.
      if (client == null) return false;
      final refreshed = await client.refreshFromHub(timeout: const Duration(seconds: 10));
      if (!ref.mounted || _pinResetEpoch != resetEpoch || !state.pinResetRequired) return false;
      if (!refreshed) return false;
    }
    final rows = await (db.select(db.profiles)
          ..where((p) => p.deleted.equals(false))
          ..where((p) => p.archived.equals(false))
          ..orderBy([(p) => OrderingTerm.asc(p.sortKey), (p) => OrderingTerm.asc(p.name)]))
        .get();
    if (!ref.mounted || _pinResetEpoch != resetEpoch || !state.pinResetRequired) return false;
    // A restore strips every PIN hash; an existing active adult PIN means
    // this is not a confirmed restored household, so refuse to overwrite it.
    if (rows.any((p) => _isAdult(p) && p.pinHash != null && p.pinHash!.trim().isNotEmpty)) return false;
    final adult = rows.where(_isAdult).firstOrNull;
    if (adult == null) return false;
    final hash = await compute(_hashPinDefault, pin);
    if (!ref.mounted || _pinResetEpoch != resetEpoch || !state.pinResetRequired) return false;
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
    if (!ref.mounted || _pinResetEpoch != resetEpoch) return false;
    // The PIN hash is already committed locally and queued for the Hub: a
    // failed kv cleanup must not report the setup as failed. A later load
    // reconciles a leftover confirmed flag against the authoritative adult PIN.
    try {
      await ref.read(sessionStoreProvider).updateLocalKv({_pinResetKey: null, _pinResetConfirmedKey: null});
    } on Object {
      // Best effort: the in-memory state below clears the gate, and a later
      // load reconciles a leftover confirmed flag with the adult PIN.
    }
    if (!ref.mounted) return true;
    if (_pinResetEpoch != resetEpoch) return false;
    _revision++;
    _pinResetEpoch++;
    _pinResetExplicit = true;
    _pinResetValue = false;
    _pinResetConfirmedExplicit = true;
    _pinResetConfirmedValue = false;
    _relock?.cancel();
    _policyLoaded = true;
    _policyError = false;
    final profiles = ref.read(profilesProvider);
    final reflected = profiles.hasValue && profiles.requireValue.any((p) => _isAdult(p) && p.pinHash != null && p.pinHash!.trim().isNotEmpty);
    state = GrownUpState(awaitingPinRefresh: !reflected, policyLoaded: true);
    return true;
  }

  /// Verifies an existing adult PIN and clears a persisted restore reset flag
  /// (SEC-1/OPS-9 recovery): used by the reset panel when a confirmed reset
  /// overlaps an active adult PIN (ambiguous restore that did not commit, or
  /// the crash window after writing a fresh PIN). On a paired display a
  /// confirmed reset first requires the authoritative Hub snapshot with an
  /// adult PIN; sync unavailable fails closed instead of trusting a stale row.
  Future<bool> recoverPinResetWithExistingPin(String pin) async {
    try {
      await _policyReady;
    } on Object {
      return false;
    }
    if (!ref.mounted || !_policyLoaded || _policyError || state.policyError || !state.policyLoaded) return false;
    if (!state.pinResetRequired || state.restoreInProgress || state.pinResetSyncPending) return false;
    if (state.lockedUntilMs > _now) return false;
    _lastUnlockError = null;
    if (!_validPinFormat(pin)) return _recordFailure();
    final session = ref.read(sessionProvider);
    final restricted = ref.read(pinHashesHiddenProvider);
    final db = ref.read(dbProvider);
    if (state.pinResetConfirmed && session.isHub) {
      final client = ref.read(syncClientProvider);
      if (client == null) {
        _lastUnlockError = _hubUnreachableMessage;
        return false;
      }
      final refreshed = await client.refreshFromHub(timeout: const Duration(seconds: 10));
      if (!ref.mounted) return false;
      if (!refreshed) {
        _lastUnlockError = _hubUnreachableMessage;
        return false;
      }
      final hasPin = await _hasPersistedAdultPin();
      if (!ref.mounted || !hasPin) return false;
    }
    final rows = restricted
        ? const <Profile>[]
        : await (db.select(db.profiles)..where((p) => p.deleted.equals(false))..where((p) => p.archived.equals(false))).get();
    if (!ref.mounted) return false;
    final adults = rows.where(_isAdult).where((p) => p.pinHash != null && p.pinHash!.trim().isNotEmpty).toList();
    String? match;
    if (!restricted && adults.isNotEmpty) {
      match = await compute(_findMatch, (pin, [for (final p in adults) (p.id, p.pinHash!)]));
      if (!ref.mounted) return false;
    }
    final paired = session.isHub;
    final api = ref.read(hubApiProvider);
    final onHub = paired && api != null;
    var hubUnavailable = paired && api == null;
    if (hubUnavailable) _lastUnlockError = _hubUnreachableMessage;
    String? proof;
    String? proofProfile;
    int? proofTtlMs;
    int? proofStarted;
    if (onHub && (restricted || (match != null && !session.admin) || adults.isEmpty)) {
      try {
        proofStarted = _now;
        final r = await api.unlockGrownUp(pin);
        if (!ref.mounted) return false;
        proof = r.proof;
        proofProfile = r.profileId;
        proofTtlMs = r.ttlMs;
      } on HubApiException catch (e) {
        if (e.status == 403 || e.status == 400 || e.status == 429) {
          match = null;
          return _recordFailure();
        }
        // 401 (revoked token) and other failures mean the Hub could not
        // verify the PIN, not that the PIN was wrong.
        hubUnavailable = true;
        _lastUnlockError = _hubUnreachableMessage;
        lock();
        return false;
      } on Object {
        hubUnavailable = true;
        _lastUnlockError = _hubUnreachableMessage;
        lock();
        return false;
      }
    }
    if (!ref.mounted) return false;
    final String? granted;
    if (restricted) {
      granted = proof != null ? proofProfile : null;
    } else if (paired && !session.admin) {
      granted = proof != null ? proofProfile : null;
    } else if (adults.isNotEmpty) {
      granted = proofProfile ?? match;
    } else {
      granted = proofProfile;
    }
    if (granted == null) {
      if (hubUnavailable && (restricted || match != null)) {
        lock();
        return false;
      }
      return _recordFailure();
    }
    final now = _now;
    final int until;
    if (proof != null) {
      final ttlMs = proofTtlMs ?? unlockFor.inMilliseconds;
      final capped = ttlMs < unlockFor.inMilliseconds ? ttlMs : unlockFor.inMilliseconds;
      final started = proofStarted ?? now;
      final elapsed = now > started ? now - started : 0;
      final remaining = capped - elapsed - proofSafetyMargin.inMilliseconds;
      if (remaining <= 0) return false;
      until = now + remaining;
    } else {
      until = now + unlockFor.inMilliseconds;
    }
    _revision++;
    _pinResetEpoch++;
    _pinResetExplicit = true;
    _pinResetValue = false;
    _pinResetConfirmedExplicit = true;
    _pinResetConfirmedValue = false;
    try {
      await ref.read(sessionStoreProvider).updateLocalKv({_pinResetKey: null, _pinResetConfirmedKey: null});
    } on Object {
      // Memory resolves; a later load re-checks authoritative state.
    }
    if (!ref.mounted) return false;
    _relock?.cancel();
    _policyLoaded = true;
    _policyError = false;
    _lastUnlockError = null;
    state = GrownUpState(profileId: granted, proof: proof, untilMs: until, policyLoaded: true);
    await _saveLockout(failures: 0, lockedUntilMs: 0);
    if (!ref.mounted) return false;
    _scheduleRelock();
    return true;
  }

  /// Local-only PIN verification for leaving an unpaired display to pair
  /// again (SPEC §9.2). The revoked token cannot mint a Hub proof (unlock
  /// would 401), but roles that keep PIN hashes (kitchen/personal) can still
  /// verify the grown-up locally; this grants no synced write authority. A
  /// restricted role has no hashes and uses the hold-to-pair path instead.
  Future<bool> unlockForPairAgain(String pin) async {
    try {
      await _policyReady;
    } on Object {
      return false;
    }
    if (!ref.mounted || !_policyLoaded || _policyError || state.policyError || state.restoreInProgress) return false;
    if (state.lockedUntilMs > _now) return false;
    if (ref.read(pinHashesHiddenProvider)) return false;
    _lastUnlockError = null;
    if (!_validPinFormat(pin)) return _recordFailure();
    final db = ref.read(dbProvider);
    final rows = await (db.select(db.profiles)..where((p) => p.deleted.equals(false))..where((p) => p.archived.equals(false))).get();
    if (!ref.mounted) return false;
    final adults = rows.where(_isAdult).where((p) => p.pinHash != null && p.pinHash!.trim().isNotEmpty).toList();
    if (adults.isEmpty) return false;
    final match = await compute(_findMatch, (pin, [for (final p in adults) (p.id, p.pinHash!)]));
    if (!ref.mounted) return false;
    if (match == null) return _recordFailure();
    _revision++;
    _lastUnlockError = null;
    state = GrownUpState(profileId: match, untilMs: _now + unlockFor.inMilliseconds, policyLoaded: true);
    await _saveLockout(failures: 0, lockedUntilMs: 0);
    if (!ref.mounted) return false;
    _scheduleRelock();
    return true;
  }

  /// Verifies [pin] against every adult's hash. Returns success. Reads the
  /// hashes directly from the database so a paused/empty provider can never
  /// skip the check (SEC-2). On a Hub display it obtains a device-bound proof
  /// (SEC-1); without one, a non-admin device fails closed for actors whose
  /// authority requires a proof.
  Future<bool> unlock(String pin) async {
    try {
      await _policyReady;
    } on Object {
      return false;
    }
    if (!ref.mounted) return false;
    if (!_policyLoaded || _policyError || state.policyError || state.pinResetRequired || state.restoreInProgress) return false;
    if (state.lockedUntilMs > _now) return false;
    if (state.profileId != null && !state.unlockedAt(_now)) lock();
    _lastUnlockError = null;
    if (!_validPinFormat(pin)) return _recordFailure();
    final restricted = ref.read(pinHashesHiddenProvider);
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
    var proofRequestStartedMs = null as int?;
    var hubUnavailable = paired && api == null;
    if (hubUnavailable) _lastUnlockError = _hubUnreachableMessage;
    var legacyHub = false;
    // An admin display's local PIN match is sufficient authority (its actor is
    // proofless anyway), so do not race the outbox push with /api/auth/unlock:
    // a stale Hub hash would turn a valid fresh PIN into a 403 and lockout.
    final adminLocalMatch = session.admin && match != null && !restricted;
    if (onHub && !adminLocalMatch && (restricted || match != null || adults.isEmpty)) {
      try {
        // Capture the local start time before the request: the Hub mints its
        // fixed TTL while handling it, so subtract the whole round trip from
        // the local deadline to never outlive the Hub proof (SEC-1).
        proofRequestStartedMs = _now;
        final r = await api.unlockGrownUp(pin);
        if (!ref.mounted) return false;
        proof = r.proof;
        proofProfile = r.profileId;
        proofTtlMs = r.ttlMs;
      } on HubApiException catch (e) {
        if (!ref.mounted) return false;
        if (e.status == 404) {
          // A Hub from before the proof endpoint does not verify proofs on
          // its kernel either: a local PIN match is the same authority as
          // before this app update. Kid-room/custom stay closed (no hashes).
          legacyHub = true;
          if (restricted) _lastUnlockError = _oldHubRestrictedMessage;
        } else if (e.status == 401) {
          // Revoked token (e.g. the /unpaired screen): the Hub could not check
          // any PIN; treat it as unavailable, never as a wrong PIN.
          hubUnavailable = true;
          _lastUnlockError = _hubUnreachableMessage;
        } else if (e.status == 403 || e.status == 400 || e.status == 429) {
          match = null;
        } else {
          hubUnavailable = true;
          _lastUnlockError = _hubUnreachableMessage;
        }
      }
    }
    if (!ref.mounted) return false;

    String? granted;
    if (restricted) {
      // Hashes are never used here: only the Hub's answer can open the gate.
      if (proof != null && proofProfile != null) granted = proofProfile;
    } else if (adults.isEmpty) {
      if (proof != null && proofProfile != null) {
        granted = proofProfile;
      } else if (legacyHub) {
        granted = rows.where(_isAdult).firstOrNull?.id;
      }
    } else {
      granted = proofProfile ?? match;
      if (granted != null && proof == null && paired && !legacyHub) {
        // Offline local-PIN unlock is only authority when policy says the
        // actor needs no proof (admin device, no adult PINs).
        if (!_actorWithoutProofAllowed(profileId: granted, rows: rows, admin: session.admin)) {
          granted = null;
        }
      }
    }
    if (granted == null) {
      if ((legacyHub && restricted) || (hubUnavailable && (restricted || match != null))) {
        // The PIN may be right; the Hub is just unreachable (or too old for
        // this restricted display). Stay locked and do not blame the PIN.
        lock();
        return false;
      }
      if (!restricted && match == null) _lastUnlockError = null;
      return _recordFailure();
    }

    final now = _now;
    final int until;
    if (proof != null) {
      // Proof deadlines are relative to the Hub's clock (SEC-1): convert the
      // Hub's TTL to a local deadline so device/Hub clock skew cannot reject a
      // valid proof or keep the local gate open past Hub expiry. The TTL was
      // minted during the unlock request, so subtract the elapsed local time
      // (bounded to unlockFor and closing early by the safety margin).
      final ttlMs = proofTtlMs ?? unlockFor.inMilliseconds;
      final capped = ttlMs < unlockFor.inMilliseconds ? ttlMs : unlockFor.inMilliseconds;
      final started = proofRequestStartedMs ?? now;
      final elapsed = now > started ? now - started : 0;
      final remaining = capped - elapsed - proofSafetyMargin.inMilliseconds;
      if (remaining <= 0) return false;
      until = now + remaining;
    } else {
      until = now + unlockFor.inMilliseconds;
    }
    _revision++;
    _lastUnlockError = null;
    state = GrownUpState(profileId: granted, proof: proof, untilMs: until, policyLoaded: true);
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
  /// enter the PIN again to mint a new proof. Privacy mode and Toddler lock
  /// are kid surfaces: taps there never extend (or keep) a proofless unlock.
  void touch() {
    if (!_policyLoaded || !state.policyLoaded || state.policyError || state.pinResetRequired || state.restoreInProgress || state.awaitingPinRefresh) return;
    final display = ref.read(displayProvider);
    final childLocked = display.privacy || display.mode == DisplayMode.privacy || ref.read(deviceSettingsProvider).toddlerLock;
    if (childLocked) {
      if (state.profileId != null) lock();
      return;
    }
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
    state = GrownUpState(profileId: state.profileId, untilMs: now + unlockFor.inMilliseconds, policyLoaded: true);
    _scheduleRelock();
  }

  void lock() {
    _revision++;
    _relock?.cancel();
    state = GrownUpState(
      pinResetRequired: state.pinResetRequired,
      pinResetConfirmed: state.pinResetConfirmed,
      pinResetSyncPending: state.pinResetSyncPending,
      restoreInProgress: state.restoreInProgress,
      awaitingPinRefresh: state.awaitingPinRefresh,
      policyLoaded: state.policyLoaded,
      policyError: state.policyError,
    );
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
  if (ref.watch(pinHashesHiddenProvider)) return profiles.whenData((_) => true);
  return profiles.whenData(_hasAdultPin);
});

/// Reactive gate state used by screens: false while profiles are loading or
/// errored, true when loaded with no adult PIN (unless a PIN reset is
/// required), else whether a grown-up has unlocked an active adult.
final grownUpOpenProvider = Provider<bool>((ref) {
  final s = ref.watch(grownUpProvider);
  if (!s.policyLoaded || s.policyError || s.pinResetRequired || s.restoreInProgress || s.awaitingPinRefresh) return false;
  final now = ref.watch(appClockProvider).nowMs();
  final profiles = ref.watch(profilesProvider);
  if (ref.watch(pinHashesHiddenProvider)) {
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
  if (!s.policyLoaded || s.policyError || s.pinResetRequired || s.restoreInProgress || s.awaitingPinRefresh) return false;
  final now = ref.watch(appClockProvider).nowMs();
  final profiles = ref.watch(profilesProvider);
  if (ref.watch(pinHashesHiddenProvider)) {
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
  if (!s.policyLoaded || s.policyError || s.pinResetRequired || s.restoreInProgress || s.awaitingPinRefresh) return null;
  final now = ref.watch(appClockProvider).nowMs();
  final profiles = ref.watch(profilesProvider);
  final restricted = ref.watch(pinHashesHiddenProvider);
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

/// Runs the grown-up gate: waits (bounded) for the persisted policy and
/// profiles to resolve, returns true at once when open, otherwise shows the
/// PIN pad and returns whether it was unlocked (SEC-2: unknown fails closed).
/// [freshPin] requires a new PIN on kid-surface exits even after a recent
/// unlock (SPEC §11.10.6). [localOnly] verifies the PIN against local hashes
/// without calling the Hub, for leaving an unpaired display to pair again.
Future<bool> ensureGrownUp(BuildContext context, WidgetRef ref, {String? reason, bool freshPin = false, bool localOnly = false}) async {
  final c = ref.read(grownUpProvider.notifier);
  // Keep the gate (and the profiles it listens to) unpaused while waiting:
  // this call can be the first reader on a screen that never watches them
  // (ARCH-1/Riverpod 3 pauses unlistened providers).
  final active = ref.listenManual(grownUpOpenProvider, (_, _) {});
  try {
    if (await c.ensureOpen(fresh: freshPin)) return true;
    if (!context.mounted) return false;
    if (localOnly && ref.read(pinHashesHiddenProvider)) return false;
    final ok = await showDSheet<bool>(
      context,
      title: 'Grown-up mode',
      id: 'grownup.sheet',
      builder: (context) => _PinSheet(reason: reason, localOnly: localOnly),
    );
    return ok ?? false;
  } finally {
    active.close();
  }
}

class _PinSheet extends ConsumerWidget {
  const _PinSheet({this.reason, this.localOnly = false});
  final String? reason;
  final bool localOnly;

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
          now: ref.watch(appClockProvider).now,
          onSubmit: (pin) async {
            final c = ref.read(grownUpProvider.notifier);
            final ok = await (localOnly ? c.unlockForPairAgain(pin) : c.unlock(pin));
            if (ok && context.mounted) {
              Navigator.of(context).pop(true);
            }
            return ok;
          },
          failureMessage: () => ref.read(grownUpProvider.notifier).unlockError,
        ),
      ),
    );
  }
}
