import 'dart:async';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/data/household.dart';
import '../core/device_start.dart';
import '../core/env.dart';
import '../core/platform/system_ui.dart';
import '../core/providers.dart';
// ───────────────────────────── Theme resolution ─────────────────────────────

/// Minutes-of-day window of the household night schedule, or null when off.
final nightWindowProvider = Provider<(int, int)?>((ref) {
  final v = ref.watch(settingMapProvider(SettingKeys.nightSchedule));
  if (v['enabled'] == false) return null;
  int? parse(Object? s) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch('${s ?? ''}');
    return m == null ? null : int.parse(m[1]!) * 60 + int.parse(m[2]!);
  }

  final start = parse(v['start']) ?? 21 * 60;
  final end = parse(v['end']) ?? 6 * 60 + 30;
  return (start, end);
});

bool inWindow(int minuteOfDay, (int, int) w) {
  final (s, e) = w;
  return s <= e ? minuteOfDay >= s && minuteOfDay < e : minuteOfDay >= s || minuteOfDay < e;
}

/// Whether the household night schedule is active right now.
final isNightTimeProvider = Provider<bool>((ref) {
  final w = ref.watch(nightWindowProvider);
  if (w == null) return false;
  ref.watch(minuteProvider);
  final time = ref.watch(householdTimeProvider);
  return inWindow(time.minuteOfDay(time.nowMs()), w);
});

// ──────────────────────────────── The room ──────────────────────────────────

/// Whether this device has an ambient light sensor (Android only); tests
/// replace it.
final hasLightSensorProvider = FutureProvider<bool>((ref) => hasLightSensor());

/// Ambient light readings in lux from this device's sensor (none off
/// Android); tests replace it.
final lightReadingsProvider = Provider<Stream<double>>((ref) => lightReadings());

/// The room as the light sensor sees it: smoothed lux (null without a
/// sensor) and whether it's dark (SPEC FR-DSP-02, §10.12).
@immutable
class Room {
  const Room({this.lux, this.dark = false});
  final double? lux;
  final bool dark;

  @override
  bool operator ==(Object other) => other is Room && other.lux == lux && other.dark == dark;

  @override
  int get hashCode => Object.hash(lux, dark);
}

/// Smooths the sensor on a one-second tick (it reports changes only, so a
/// room that stays dark sends nothing). Wall displays only; the tick starts
/// with the first reading.
class RoomController extends Notifier<Room> {
  final _ambient = AmbientLight();
  final _dark = DarkRoom();
  double? _raw;
  Timer? _tick;

  @override
  Room build() {
    final personal = ref.watch(deviceSettingsProvider.select((s) => s.isPersonal));
    if (personal) return const Room();
    final sub = ref.watch(lightReadingsProvider).listen((lux) {
      final first = _raw == null;
      _raw = lux;
      if (first) _sample();
      _tick ??= Timer.periodic(const Duration(seconds: 1), (_) => _sample());
    });
    ref.onDispose(() {
      unawaited(sub.cancel());
      _tick?.cancel();
      _tick = null;
    });
    return const Room();
  }

  void _sample() {
    final raw = _raw;
    if (raw == null) return;
    final now = ref.read(idleClockProvider)();
    final lux = _ambient.add(raw, now);
    final next = Room(lux: (lux * 10).roundToDouble() / 10, dark: _dark.update(lux, now));
    if (next != state) state = next;
  }
}

final roomProvider = NotifierProvider<RoomController, Room>(RoomController.new);

/// Night now: the household schedule, or a dark room on a display that
/// asks for that (§10.12).
final nightNowProvider = Provider<bool>((ref) {
  if (ref.watch(isNightTimeProvider)) return true;
  return ref.watch(deviceSettingsProvider.select((s) => s.darkRoomNight)) && ref.watch(roomProvider.select((r) => r.dark));
});

/// Sun up at the household location (true when the location is unknown).
final isDaylightProvider = Provider<bool>((ref) {
  final loc = ref.watch(householdLocationProvider);
  ref.watch(minuteProvider);
  final time = ref.watch(householdTimeProvider);
  if (loc == null) {
    final m = time.minuteOfDay(time.nowMs());
    return m >= 7 * 60 && m < 19 * 60;
  }
  final today = time.today();
  return sunTimesFor(today, loc.$1, loc.$2, time).isDaylightAt(time.nowMs());
});

/// The theme to render (SPEC §11.6). `auto`: Night during the night schedule
/// on wall displays, Evening between sunset and sunrise, Light otherwise.
final themeModeProvider = Provider<DThemeMode>((ref) {
  final s = ref.watch(deviceSettingsProvider);
  switch (s.theme) {
    case 'light':
      return DThemeMode.light;
    case 'evening':
    case 'dark':
      return DThemeMode.evening;
    case 'night':
      return DThemeMode.night;
  }
  if (!s.isPersonal && s.nightMode && ref.watch(nightNowProvider)) return DThemeMode.night;
  return ref.watch(isDaylightProvider) ? DThemeMode.light : DThemeMode.evening;
});

// ─────────────────────────────── Orientation ────────────────────────────────

/// How the screen turns (SPEC FR-DEV-05). A wall display follows the
/// accelerometer even when Android's own auto-rotate is off: frame ROMs can
/// switch it off at every boot, and nobody is there to switch it back. A
/// personal device keeps its user's rotation lock. The setting can also hold
/// the display in landscape or portrait.
String orientationMode({required bool personal, required String setting}) => switch (setting) {
      'landscape' => 'landscape',
      'portrait' => 'portrait',
      _ => personal ? 'user' : 'sensor',
    };

/// Applies [orientationMode] each time it changes.
final orientationProvider = Provider<String>((ref) {
  final mode = ref.watch(deviceSettingsProvider.select((s) => orientationMode(personal: s.isPersonal, setting: s.orientation)));
  unawaited(applyOrientation(mode));
  return mode;
});

/// Wall displays hide Android's status bar: under a kiosk it's an empty
/// strip across the top (its contents are locked away), and a frame has no
/// notifications to show anyway. Personal devices keep theirs. True while
/// the bars are hidden.
final systemBarsProvider = Provider<bool>((ref) {
  final hidden = !ref.watch(deviceSettingsProvider.select((s) => s.isPersonal));
  unawaited(applySystemBars(hidden: hidden));
  return hidden;
});

/// Performance tier for this device (SPEC §6.2), with the device override.
/// Android's RAM answer and the override both arrive a moment after launch.
/// Until then it is the tier of last time, so a weak display doesn't draw its
/// first frames at full effects and then rebuild everything. Only a device's
/// first start has to guess.
final perfTierProvider = Provider<PerfTier>((ref) {
  final saved = ref.watch(savedTierProvider);
  if (saved != null && !ref.watch(_tierKnownProvider)) return saved;
  final override = ref.watch(deviceSettingsProvider.select((s) => s.tierOverride));
  final m = ref.watch(deviceMemoryProvider).value;
  final tier = detectTier(isWeb: kIsWeb, isDesktop: AppEnv.isDesktop, override: override, totalRamMb: m?.ramMb, lowRamDevice: m?.lowRam ?? false);
  debugPrint('Dearth perf tier: ${tier.name}${m == null ? ' (platform memory unknown)' : ' (${m.ramMb} MB, low-ram: ${m.lowRam})'}');
  return tier;
});

/// The tier this device settled on last time, read before the first frame
/// ([DeviceStart]); null on its first start.
final savedTierProvider = Provider<PerfTier?>((ref) => null);

/// Whether everything [perfTierProvider] depends on has answered.
final _tierKnownProvider = Provider<bool>((ref) {
  bool answered(AsyncValue<Object?> v) => v.hasValue || v.hasError;
  return answered(ref.watch(deviceMemoryProvider)) && ref.watch(thisDeviceProvider.select(answered));
});

/// Saves the settled tier for the next start; again when the session changes,
/// because pairing or starting over wipes the database.
final rememberTierProvider = Provider<void>((ref) {
  ref.watch(sessionProvider);
  if (!ref.watch(_tierKnownProvider)) return;
  unawaited(ref.watch(dbProvider).kvSet(StartKeys.perfTier, ref.watch(perfTierProvider).name));
});

/// What Android reports about this device's memory, or null until (or
/// unless) it answers. Feeds [perfTierProvider].
final deviceMemoryProvider = FutureProvider<({int ramMb, bool lowRam})?>((ref) => deviceMemory());

// ─────────────────────────────── Display modes ──────────────────────────────

/// Display modes (SPEC §10.12), in priority order Off > Night > Privacy >
/// Screensaver > Active.
enum DisplayMode { active, screensaver, night, off, privacy }

@immutable
class DisplayState {
  const DisplayState({this.mode = DisplayMode.active, this.wokeAtMs = 0, this.keepAwakeUntilMs = 0, this.privacy = false});
  final DisplayMode mode;

  /// Privacy mode remembers its request across Night so morning returns to
  /// photos+clock until a grown-up enters their PIN (FR-DSP-01).
  final bool privacy;

  /// Last time a touch woke the display out of Night (dim UI for 60 s).
  final int wokeAtMs;

  /// "Keep awake 1 h" override (FR-DSP-01).
  final int keepAwakeUntilMs;

  DisplayState copyWith({DisplayMode? mode, int? wokeAtMs, int? keepAwakeUntilMs, bool? privacy}) =>
      DisplayState(mode: mode ?? this.mode, wokeAtMs: wokeAtMs ?? this.wokeAtMs, keepAwakeUntilMs: keepAwakeUntilMs ?? this.keepAwakeUntilMs, privacy: privacy ?? this.privacy);
}

/// The privacy request loaded from device-local storage before the first
/// frame ([DeviceStart]); null while boot has not supplied it, so the
/// controller keeps the privacy frame up until the stored key is read.
final savedPrivacyProvider = Provider<bool?>((ref) => null);

/// Persists the device-local privacy request (FR-DSP-01) in `kv_entries`, so
/// a reload, a new tab or a reboot cannot expose the family UI. Only
/// [DisplayController.enterPrivacy] and [DisplayController.exitPrivacy] write
/// it; exitPrivacy is called after the grown-up PIN check.
final privacyPersistProvider = Provider<Future<void> Function(bool active)>((ref) {
  final db = ref.watch(dbProvider);
  return (active) async {
    if (active) {
      await db.kvSet(StartKeys.privacy, 'true');
    } else {
      await db.kvDelete(StartKeys.privacy);
    }
  };
});

/// The idle engine's clock, epoch ms. It measures time since the last touch,
/// not "today" (that goes through HouseholdTime); tests replace it.
final idleClockProvider = Provider<int Function()>((ref) => () => DateTime.now().millisecondsSinceEpoch);

/// The idle engine: tracks touches, enters the screensaver after the idle
/// timeout and Night (the clock, or the screen off) during the night; any
/// touch wakes, but a screen that is physically off can't feel one, so Off
/// is only for the night schedule, which ends it (FR-DSP-03).
class DisplayController extends Notifier<DisplayState> {
  Timer? _idle;
  int _lastActivityMs = 0;
  bool _privacyTouched = false;

  @override
  DisplayState build() {
    ref.onDispose(() => _idle?.cancel());
    // Re-evaluate when the night schedule or settings change.
    ref.listen(nightNowProvider, (_, night) => _evaluate(night: night));
    // A dark room's night clock becomes Off when the schedule starts.
    ref.listen(isNightTimeProvider, (_, _) => _evaluate(night: ref.read(nightNowProvider)));
    ref.listen(deviceSettingsProvider, (_, _) => _restartIdle());
    ref.listen(householdIdleMinutesProvider, (_, _) => _restartIdle());
    // Startup reads the stored flag before the first frame; when a container
    // starts without it (tests), fail closed and read the local key.
    final saved = ref.watch(savedPrivacyProvider);
    final privacy = saved ?? true;
    if (saved == null) unawaited(_loadStoredPrivacy());
    Future.microtask(_restartIdle);
    return DisplayState(privacy: privacy, mode: privacy ? _privateMode : DisplayMode.active);
  }

  Future<void> _loadStoredPrivacy() async {
    var stored = true;
    try {
      stored = parseStoredPrivacy(await ref.read(dbProvider).kvGet(StartKeys.privacy));
    } on Object {
      // An unreadable local store keeps the privacy frame (fail closed).
    }
    if (!ref.mounted || _privacyTouched || state.privacy == stored) return;
    state = DisplayState(privacy: stored, mode: stored ? _privateMode : DisplayMode.active);
  }

  void _persistPrivacy(bool active) {
    try {
      final persist = ref.read(privacyPersistProvider);
      unawaited(Future<void>.sync(() => persist(active)).catchError((Object _) {}));
    } on Object {
      // A test container without storage keeps the in-memory privacy state.
    }
  }

  /// Privacy or Night/Off when the night schedule outranks privacy.
  DisplayMode get _privateMode {
    final s = ref.read(deviceSettingsProvider);
    return ref.read(nightNowProvider) && s.nightMode ? _nightMode(s) : DisplayMode.privacy;
  }

  bool get _enabled {
    final s = ref.read(deviceSettingsProvider);
    return !s.isPersonal && !ref.read(envProvider).e2e;
  }

  int get _now => ref.read(idleClockProvider)();

  /// Any touch on the app.
  void activity() {
    if (state.privacy && state.mode == DisplayMode.privacy) return;
    _lastActivityMs = _now;
    if (state.mode != DisplayMode.active) {
      wake();
      return;
    }
    _restartIdle();
  }

  /// Privacy mode (SPEC §10.12): photos and clock only, exited with the
  /// grown-up PIN. Priority: Off > Night > Privacy > Screensaver > Active.
  void enterPrivacy() {
    _privacyTouched = true;
    _idle?.cancel();
    state = state.copyWith(privacy: true, mode: _privateMode);
    _persistPrivacy(true);
  }

  void exitPrivacy() {
    _privacyTouched = true;
    state = state.copyWith(privacy: false, mode: DisplayMode.active, wokeAtMs: _now);
    _lastActivityMs = _now;
    _persistPrivacy(false);
    _restartIdle();
  }

  /// A touch on the photo frame, the night clock or a dark screen. It counts
  /// as activity: the idle timeout runs from here, not from the last touch
  /// before the screen went idle, which had long expired and sent a woken
  /// frame straight back to its photos.
  void wake() {
    _lastActivityMs = _now;
    state = state.copyWith(mode: state.privacy ? DisplayMode.privacy : DisplayMode.active, wokeAtMs: _now);
    _restartIdle();
  }

  /// Starts the photo frame now (nav rail button, remote "sleep"). Privacy
  /// (FR-DSP-01) stays private: a remote sleep or nav tap may not replace the
  /// private photo+clock frame with the normal overlays.
  void startScreensaver() {
    _idle?.cancel();
    if (state.privacy) {
      state = state.copyWith(mode: _privateMode);
      return;
    }
    state = state.copyWith(mode: DisplayMode.screensaver);
  }

  void keepAwakeFor(Duration d) {
    if (state.privacy) {
      // Keep the request for after the PIN exit, but never wake the app UI
      // under the private frame.
      state = state.copyWith(keepAwakeUntilMs: _now + d.inMilliseconds);
      return;
    }
    state = state.copyWith(keepAwakeUntilMs: _now + d.inMilliseconds, mode: DisplayMode.active);
    _restartIdle();
  }

  void _restartIdle() {
    _idle?.cancel();
    if (!_enabled) return;
    final night = ref.read(nightNowProvider) && ref.read(deviceSettingsProvider).nightMode;
    final s = ref.read(deviceSettingsProvider);
    final int minutes = s.idleMinutes ?? ref.read<int>(householdIdleMinutesProvider);
    // In Night, a touch shows a dim UI for 60 s, then Night resumes.
    final timeout = night ? const Duration(seconds: 60) : Duration(minutes: minutes.clamp(1, 240));
    final since = _now - _lastActivityMs;
    final remaining = _lastActivityMs == 0 ? timeout : timeout - Duration(milliseconds: since);
    _idle = Timer(remaining.isNegative ? Duration.zero : remaining, _onIdle);
  }

  void _onIdle() {
    if (!_enabled) return;
    if (state.keepAwakeUntilMs > _now) {
      _idle = Timer(Duration(milliseconds: state.keepAwakeUntilMs - _now), _onIdle);
      return;
    }
    final s = ref.read(deviceSettingsProvider);
    if (ref.read(nightNowProvider) && s.nightMode) {
      state = state.copyWith(mode: _nightMode(s));
    } else if (state.privacy) {
      state = state.copyWith(mode: DisplayMode.privacy);
    } else if (s.screensaver) {
      state = state.copyWith(mode: DisplayMode.screensaver);
    }
  }

  /// The night clock, or Off when the display asks for the screen off and
  /// the night schedule (not just a dark room) will end it.
  DisplayMode _nightMode(DeviceSettings s) => s.nightScreen == 'off' && ref.read(isNightTimeProvider) ? DisplayMode.off : DisplayMode.night;

  void _evaluate({required bool night}) {
    if (!_enabled) return;
    final s = ref.read(deviceSettingsProvider);
    final dark = state.mode == DisplayMode.night || state.mode == DisplayMode.off;
    final nightActive = night && s.nightMode;
    if (nightActive && (state.privacy || state.mode == DisplayMode.screensaver || state.mode == DisplayMode.privacy || (dark && state.mode != _nightMode(s)))) {
      state = state.copyWith(mode: _nightMode(s));
    } else if (!nightActive && (dark || state.mode == DisplayMode.privacy)) {
      // Morning: back to privacy if still requested, else the photo frame.
      state = state.copyWith(mode: state.privacy ? DisplayMode.privacy : (s.screensaver ? DisplayMode.screensaver : DisplayMode.active));
    }
    _restartIdle();
  }
}

/// The household's screensaver timeout in minutes; a device can override it.
final householdIdleMinutesProvider = Provider<int>((ref) {
  final v = ref.watch(settingMapProvider(SettingKeys.screensaver));
  return (v['idleMinutes'] as num?)?.toInt() ?? 5;
});

final displayProvider = NotifierProvider<DisplayController, DisplayState>(DisplayController.new);
