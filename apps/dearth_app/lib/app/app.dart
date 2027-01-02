import 'dart:async';
import 'dart:ui' as ui;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/clock_check.dart';
import '../core/data/household.dart';
import '../core/env.dart';
import '../core/errors.dart';
import '../core/platform/frame_tool.dart';
import '../core/platform/freekiosk.dart';
import '../core/platform/keyboard_allow.dart';
import '../core/platform/platform.dart';
import '../core/providers.dart';
import '../core/sync/sync_client.dart';
import '../core/update/updater.dart';
import '../features/calendar/views/grid_painters.dart';
import '../features/doorbell/doorbell.dart';
import '../features/photos/screensaver.dart';
import '../features/timers/timers.dart';
import '../features/toybox/games/paint.dart';
import 'clock_layer.dart';
import 'destinations.dart';
import 'display_state.dart';
import 'frame.dart';
import 'grown_up.dart';
import 'reminders.dart';
import 'router.dart';
import 'toddler.dart';

/// Root of the app: router + theme frame.
class DearthApp extends ConsumerWidget {
  const DearthApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    // Keep the sync client alive for the whole session.
    ref.watch(syncClientProvider);
    return MaterialApp.router(
      title: 'Dearth',
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      theme: _fallbackTheme,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en', 'US'), Locale('en')],
      builder: (context, child) => AppFrame(child: child ?? const SizedBox.shrink()),
    );
  }
}

final ThemeData _fallbackTheme = buildThemeData(
  DTheme(colors: DColors.light, scale: 1, displayClass: DisplayClass.tablet, policy: TierPolicy.of(PerfTier.t2)),
);

/// Global key of the root repaint boundary (remote screenshots, FR-ADM-02).
final GlobalKey screenshotBoundaryKey = GlobalKey(debugLabel: 'screenshot');

/// Computes tokens for this device (display class, uiScale, tier, theme) and
/// hosts app-wide layers: toasts, idle tracking, screensaver/night.
class AppFrame extends ConsumerStatefulWidget {
  const AppFrame({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<AppFrame> createState() => _AppFrameState();
}

class _AppFrameState extends ConsumerState<AppFrame> with WidgetsBindingObserver {
  Object? _themeKey;
  ThemeData? _theme;
  DTheme? _dt;
  final List<int> _taps = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(syncClientProvider)?.nudge();
      // deploy_frame.sh hands over FreeKiosk's key by bringing the app to
      // the front with it.
      ref.invalidate(freeKioskProvider);
    }
  }

  @override
  void didHaveMemoryPressure() {
    // SPEC §12.6: drop decoded images under memory pressure, the ones
    // drawn here, layout caches, keep-alives and the shell's recent branch.
    PaintingBinding.instance.imageCache.clear();
    EmojiImages.instance.clear();
    DStillPaint.clearShared();
    clearPaintStampCache();
    GridPainter.clearLabelCache();
    dropKeptData();
    ref.read(memoryPressureProvider.notifier).signal();
  }

  DTheme _resolveTheme(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final dc = resolveDisplayClass(size);
    final s = ref.watch(deviceSettingsProvider);
    final mode = ref.watch(themeModeProvider);
    final tier = ref.watch(perfTierProvider);
    final reduced = s.reducedMotion || MediaQuery.disableAnimationsOf(context) || ref.watch(envProvider).e2e;
    final scale = computeUiScale(
      logicalSize: size,
      devicePixelRatio: dpr,
      displayClass: dc,
      diagonalInches: s.diagonalIn,
      distance: ViewingDistance.parse(s.viewingDistance),
      userScale: s.userScale,
    );
    final textScale = s.textScale.clamp(0.85, 1.5);
    final key = (mode, (scale * 100).round(), dc, tier, reduced, textScale, s.highContrast, s.colorBlind, s.haptics);
    if (key != _themeKey || _dt == null) {
      _themeKey = key;
      _dt = DTheme(
        colors: DColors.of(mode, highContrast: s.highContrast, colorBlind: s.colorBlind),
        scale: (scale * 100).round() / 100,
        displayClass: dc,
        policy: TierPolicy.of(tier),
        reducedMotion: reduced,
        textScale: textScale,
        haptics: s.haptics,
      );
      _theme = buildThemeData(_dt!);
      PaintingBinding.instance.imageCache.maximumSizeBytes = TierPolicy.of(tier).imageCacheMb << 20;
    }
    return _dt!;
  }

  void _pointerDown(PointerDownEvent event) {
    if (ref.read(displayProvider).mode == DisplayMode.active) ref.read(displayProvider.notifier).activity();
    ref.read(grownUpProvider.notifier).touch();
    if (!ref.read(tapStormEnabledProvider)) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    _taps
      ..removeWhere((t) => now - t > 1000)
      ..add(now);
    if (_taps.length < 6) return;
    _taps.clear();
    if (ref.read(displayProvider).mode != DisplayMode.active || ref.read(littleHandsProvider)) return;
    // Kid surfaces are meant for tapping storms (SPEC §11.10 rule 3).
    final path = ref.read(routerProvider).routerDelegate.currentConfiguration.uri.path;
    // The effective role follows the session/Welcome on paired displays and
    // the local devices row in demo/Toybox mode (SEC-15): a stale row cannot
    // keep the overlay off after a demotion or turn it on after a promotion.
    final role = ref.read(effectiveRoleProvider);
    final kidSurface = ref.read(sessionProvider).isToybox || role == DeviceRole.kidRoom || path.startsWith('/toybox') || path.startsWith('/kids');
    if (!kidSurface) {
      // The overlay covers the pointer only on the next build; the pointer
      // that tripped the detector is still hit-tested to the control under
      // it, so its up event would fire that control's onTap. Cancel it now
      // (the cancel is dispatched before the next pointer event).
      GestureBinding.instance.cancelPointer(event.pointer);
      ref.read(littleHandsProvider.notifier).show();
    }
  }

  @override
  Widget build(BuildContext context) {
    _resolveTheme(context);
    final display = ref.watch(displayProvider.select((d) => d.mode));
    final active = display == DisplayMode.active;
    final privacy = ref.watch(displayProvider.select((d) => d.privacy || d.mode == DisplayMode.privacy));
    final toddlerLock = ref.watch(deviceSettingsProvider.select((s) => s.toddlerLock));
    final littleHands = ref.watch(littleHandsProvider);
    // Finished timers ring on every display, whatever it shows (FR-TMR-01).
    ref.listen(timerAlarmProvider, (_, _) {});
    // Reminder and doorbell controllers run for the whole session even while
    // privacy or Toddler lock hides their layers: due reminders count as shown
    // and rings queue without waking or chiming until a grown-up exits.
    ref.listen(reminderProvider, (_, _) {});
    ref.listen(doorbellProvider, (_, _) {});
    ref.listen(orientationProvider, (_, _) {});
    ref.listen(systemBarsProvider, (_, _) {});
    // The panel's brightness and power follow the display mode (FR-DSP-02/03).
    ref.listen(brightnessProvider, (_, _) {});
    ref.listen(screenPowerProvider, (_, _) {});
    // The next start opens at this device's tier (SPEC §12.8).
    ref.listen(rememberTierProvider, (_, _) {});
    // The developer's tools over ADB (tool/perf_gate.sh), onboarding included.
    ref.listen(frameToolProvider, (_, _) {});
    // New releases from GitHub, on Android (SPEC §15.3).
    ref.listen(appUpdaterProvider, (_, _) {});
    // Allwinner frames block a keyboard their ROM doesn't know until told.
    ref.listen(keyboardAllowProvider, (_, _) {});
    return Theme(
      data: _theme!,
      child: DThemeScope(
        theme: _dt!,
        child: _Effects(
        child: RepaintBoundary(
          key: screenshotBoundaryKey,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _pointerDown,
            child: Stack(
              fit: StackFit.expand,
              children: [
                IgnorePointer(
                  ignoring: littleHands,
                  child: ExcludeSemantics(
                    excluding: littleHands,
                    child: Offstage(
                      offstage: !active,
                      child: TickerMode(
                        enabled: active,
                        child: DToastHost(controller: ref.watch(toastProvider), suppress: toddlerLock, child: widget.child),
                      ),
                    ),
                  ),
                ),
                const _DisplayLayer(),
                // Privacy mode and Toddler lock hide calendar reminders and
                // the doorbell until a grown-up exits them (FR-DSP-01,
                // SPEC §9.3).
                if (!toddlerLock && !privacy) const ReminderLayer(),
                // A doorbell ring wakes the display and covers whatever it shows (FR-HA-03).
                if (!toddlerLock && !privacy) const DoorbellLayer(),
                if (littleHands && active) const LittleHandsLayer(),
                // Above everything until the clock is set (frames after a power cut).
                const ClockLayer(),
              ],
            ),
          ),
        ),
      ),
      ),
    );
  }
}

/// Screensaver, night clock or off, above the app (SPEC §10.12).
class _DisplayLayer extends ConsumerWidget {
  const _DisplayLayer();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(displayProvider.select((d) => d.mode));
    final child = switch (mode) {
      DisplayMode.active => const SizedBox.shrink(key: ValueKey('active')),
      DisplayMode.screensaver => const Screensaver(key: ValueKey('ss')),
      DisplayMode.night => const NightClock(key: ValueKey('night')),
      DisplayMode.privacy => const Screensaver(key: ValueKey('privacy'), privacy: true),
      DisplayMode.off => GestureDetector(
          key: const ValueKey('off'),
          behavior: HitTestBehavior.opaque,
          onTap: () => ref.read(displayProvider.notifier).wake(),
          child: const ColoredBox(color: Colors.black),
        ),
    };
    // This layer sits above the Navigator, outside every Scaffold: without a
    // Material its text inherits MaterialApp's fallback style (yellow double
    // underline). No AnimatedSwitcher here: its fade is an opacity layer over
    // the whole screen (600 ms over a full-screen photo frame), which Impeller
    // pays as an offscreen pass every frame. The photo frame fades its own
    // images in through their alpha; the switch is immediate (AGENTS rule 8,
    // SPEC §12.3).
    return Material(type: MaterialType.transparency, child: child);
  }
}

/// Side effects tied to settings: wake lock, telemetry source.
class _Effects extends ConsumerStatefulWidget {
  const _Effects({required this.child});
  final Widget child;

  @override
  ConsumerState<_Effects> createState() => _EffectsState();
}

class _EffectsState extends ConsumerState<_Effects> {
  bool _applyingCalibration = false;

  @override
  void initState() {
    super.initState();
    _applyWakeLock(ref.read(deviceSettingsProvider), ref.read(effectiveRoleProvider));
    Future.microtask(_applyPendingCalibration);
  }

  /// Applies first-run calibration once the device row exists (after pairing
  /// or Solo startup): direct device columns, as Settings writes them (UX-7).
  Future<void> _applyPendingCalibration() async {
    if (_applyingCalibration) return;
    final s = ref.read(sessionProvider);
    if (!s.isReady) return;
    final d = ref.read(thisDeviceProvider).value;
    if (d == null) return;
    _applyingCalibration = true;
    try {
      final db = ref.read(dbProvider);
      final raw = await db.kvGet('onboarding.calibration');
      if (raw == null) return;
      final j = decodeJsonMap(raw);
      final columns = <String, Object?>{
        if (j['diagonalIn'] is num) 'diagonal_in': (j['diagonalIn']! as num).toDouble(),
        if (j['viewingDistance'] is String) 'viewing_distance': j['viewingDistance'],
        if (j['orientation'] is String) 'orientation': j['orientation'],
      };
      if (columns.isNotEmpty) {
        final current = DeviceSettings.fromRow(d, sessionRole: s.role);
        await updateDeviceSettings(ref.read(writerProvider), deviceId: s.effectiveDeviceId, current: current, columns: columns);
      }
      await db.kvDelete('onboarding.calibration');
    } on Object {
      // Leave the record for the next start; Settings still offers the controls.
    } finally {
      _applyingCalibration = false;
    }
  }

  void _applyWakeLock(DeviceSettings s, String effectiveRole) {
    // Phones stay awake only when this display is actually Personal; the
    // effective role keeps a stale devices row from suppressing wake lock
    // after a role change (SEC-15).
    final on = s.keepAwake && effectiveRole != DeviceRole.personal;
    unawaited(() async {
      try {
        await WakelockPlus.toggle(enable: on);
      } on Object {
        // Unsupported platform or insecure web origin: the OS default applies.
      }
    }());
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(deviceSettingsProvider, (_, s) {
      _applyWakeLock(s, ref.read(effectiveRoleProvider));
      unawaited(_applyPendingCalibration());
    });
    ref.listen(effectiveRoleProvider, (_, role) {
      _applyWakeLock(ref.read(deviceSettingsProvider), role);
    });
    ref.listen(thisDeviceProvider, (_, _) => unawaited(_applyPendingCalibration()));
    ref.listen(sessionProvider, (_, _) => unawaited(_applyPendingCalibration()));
    return widget.child;
  }
}

// ──────────────────────────── Remote commands ───────────────────────────────

/// Handles Hub → device commands (SPEC FR-CMP-05, FR-ADM-02).
CommandHandler appCommandHandler(Ref ref) => (command, args) async {
      switch (command) {
        case 'wake':
          ref.read(displayProvider.notifier).wake();
          return {'mode': ref.read(displayProvider).mode.name};
        case 'sleep':
          ref.read(displayProvider.notifier).startScreensaver();
          return {'mode': ref.read(displayProvider).mode.name};
        case 'chime':
        case 'announce':
          ref.read(toastProvider).show('${args['message'] ?? 'Hello from the Hub'}', emoji: '📣', duration: const Duration(seconds: 12));
          ref.read(displayProvider.notifier).wake();
          return {'shown': true};
        case 'reload':
          ref.read(syncClientProvider)?.nudge();
          reloadApp();
          return {'reloaded': true};
        case 'screenshot':
          return captureScreenshot(ref);
        default:
          throw UnsupportedError('Unknown command $command');
      }
    };

/// Renders the app's own layer to PNG and uploads it (adb screencap returns
/// 0 bytes on the frame; SPEC FR-ADM-02).
Future<Map<String, Object?>> captureScreenshot(Ref ref) async {
  final boundary = screenshotBoundaryKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
  final api = ref.read(hubApiProvider);
  if (boundary == null || api == null) throw StateError('No screen to capture');
  final image = await boundary.toImage(pixelRatio: 0.75);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  if (bytes == null) throw StateError('Encoding failed');
  final blob = await api.uploadBlob(bytes.buffer.asUint8List(), 'image/png');
  return {'sha': blob['sha'], 'width': blob['width'], 'height': blob['height']};
}

/// Telemetry fields the device reports to the Hub (SPEC FR-ADM-01).
Map<String, Object?> Function() appTelemetry(Ref ref) {
  final started = DateTime.now();
  return () => {
        ...ref.read(frameStatsProvider).take(),
        'rssMb': ?processRssMb(),
        'lux': ?ref.read(roomProvider).lux,
        'brightness': ?ref.read(brightnessProvider),
        'screenOff': ref.read(screenPowerProvider),
        'freekiosk': ?ref.read(freeKioskProvider).value?.link.name,
        'clockSet': ref.read(clockSetProvider),
        'role': ref.read(effectiveRoleProvider),
        'tier': ref.read(perfTierProvider).name,
        'theme': ref.read(themeModeProvider).name,
        'mode': ref.read(displayProvider).mode.name,
        'uptimeS': DateTime.now().difference(started).inSeconds,
        'web': kIsWeb,
        'desktop': AppEnv.isDesktop,
        'today': ref.read(householdTimeProvider).today().iso,
        'schema': kSchemaMajor,
        'errors': List<String>.unmodifiable(recentErrors),
      };
}
