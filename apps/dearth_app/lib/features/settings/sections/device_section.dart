import 'dart:async';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/destinations.dart';
import '../../../app/display_state.dart';
import '../../../app/frame.dart';
import '../../../app/grown_up.dart';
import '../../../core/data/household.dart';
import '../../../core/platform/freekiosk.dart';
import '../../../core/platform/system_ui.dart';
import '../../../core/providers.dart';
import '../../../core/sound.dart';
import '../settings_screen.dart';
import 'install_group.dart';

/// This device's media volume as (level, max), where Dearth can set it.
final mediaVolumeProvider = FutureProvider.autoDispose<(int, int)?>((ref) => mediaVolume());

/// Volume steps a family can tell apart: share of the device's maximum.
const List<(double, String)> kVolumeSteps = [(0, 'Off'), (0.25, 'Quiet'), (0.5, 'Medium'), (0.75, 'Loud'), (1, 'Max')];

/// Human name for every device role, including the ones the role picker
/// does not offer (FR-DEV-02/03).
String deviceRoleLabel(String role) => switch (role) {
      DeviceRole.kitchen => 'Kitchen',
      DeviceRole.personal => 'Personal',
      DeviceRole.entry => 'Entry',
      DeviceRole.kidRoom => 'Kid room',
      DeviceRole.custom => 'Custom',
      _ => role,
    };

/// Per-device display settings (SPEC FR-DEV-05, §11.2 uiScale, §11.6 themes).
/// When it goes idle is in Photo frame & night, with the household's idle
/// settings.
class DeviceSection extends ConsumerWidget {
  const DeviceSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final s = ref.watch(deviceSettingsProvider);
    final session = ref.watch(sessionProvider);
    final role = ref.watch(effectiveRoleProvider);
    final isPersonal = role == DeviceRole.personal;
    final tier = ref.watch(perfTierProvider);
    final restricted = ref.watch(restrictedWriteRoleProvider);
    final writer = ref.read(writerProvider);
    Future<bool> patch(Map<String, Object?> p, {Map<String, Object?> columns = const {}}) =>
        runSettingsWrite(ref, () => updateDeviceSettings(writer, deviceId: session.effectiveDeviceId, current: s, patch: p, columns: columns));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          title: 'Look',
          children: [
            ChoiceRow<String>(
              title: 'Theme',
              subtitle: 'Auto follows sunset and the night schedule',
              idPrefix: 'device.theme',
              options: const [('auto', 'Auto'), ('light', 'Light'), ('evening', 'Evening'), ('night', 'Night')],
              value: s.theme,
              onChanged: (v) => patch({'theme': v}),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: t.space.md, vertical: t.space.xs),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text('Size', style: t.text.body.copyWith(fontWeight: FontWeight.w600))),
                      tid('device.scale.value', Text('${(s.userScale * 100).round()}%', style: t.text.label)),
                    ],
                  ),
                  Semantics(
                    identifier: 'device.scale',
                    child: Slider(
                      value: s.userScale.clamp(0.8, 1.4),
                      min: 0.8,
                      max: 1.4,
                      divisions: 12,
                      onChanged: (v) => patch({'scale': (v * 100).round() / 100}),
                    ),
                  ),
                ],
              ),
            ),
            ChoiceRow<String>(
              title: 'Viewing distance',
              subtitle: 'How far people usually stand from this screen',
              idPrefix: 'device.distance',
              options: const [('near', 'Near'), ('room', 'Room'), ('far', 'Across')],
              value: s.viewingDistance,
              onChanged: (v) => patch(const {}, columns: {'viewing_distance': v}),
            ),
            DSwitchRow(
              id: 'device.reducedmotion',
              title: 'Reduce motion',
              subtitle: 'Short fades instead of animations',
              value: s.reducedMotion,
              onChanged: (v) => patch({'reducedMotion': v}),
            ),
            DListRow(
              id: 'device.diagonal',
              title: 'Screen size',
              subtitle: s.diagonalIn == null ? 'Not set · using this display class’s default' : '${s.diagonalIn!.toStringAsFixed(1)}″ diagonal',
              chevron: true,
              onTap: () async {
                final inches = await showDSheet<double>(
                  context,
                  title: 'Screen size',
                  id: 'device.diagonal.sheet',
                  builder: (sheet) {
                    final st = DTheme.of(sheet);
                    var value = s.diagonalIn ?? 27.0;
                    return StatefulBuilder(builder: (context, setSheet) => Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text('Measure the lit diagonal of the screen. Type sizes follow it (SPEC FR-SET-01).', style: st.text.body.copyWith(color: st.colors.inkSecondary)),
                            SizedBox(height: st.space.md),
                            Text('${value.toStringAsFixed(1)} inches', style: st.text.h2),
                            Slider(
                              value: value.clamp(7, 85),
                              min: 7,
                              max: 85,
                              divisions: 156,
                              label: '${value.toStringAsFixed(1)}″',
                              onChanged: (v) => setSheet(() => value = v),
                            ),
                            SizedBox(height: st.space.sm),
                            DButton(label: 'Save screen size', id: 'device.diagonal.save', expand: true, onPressed: () => Navigator.of(sheet).pop(value)),
                          ],
                        ));
                  },
                );
                if (inches != null) await patch(const {}, columns: {'diagonal_in': (inches * 10).round() / 10});
              },
            ),
          ],
        ),
        SettingsGroup(
          title: 'Accessibility',
          footer: 'Text size is independent of the layout size above, so a room-distance screen can stay readable without overflowing.',
          children: [
            ChoiceRow<double>(
              title: 'Text size',
              idPrefix: 'device.textscale',
              options: const [(1.0, 'Standard'), (1.15, 'Large'), (1.3, 'Larger')],
              value: [1.0, 1.15, 1.3].contains(s.textScale) ? s.textScale : 1.0,
              onChanged: (v) => patch({'textScale': v}),
            ),
            DSwitchRow(
              id: 'device.highcontrast',
              title: 'High contrast',
              subtitle: 'Maximum contrast for bright rooms and low vision',
              value: s.highContrast,
              onChanged: (v) => patch({'highContrast': v}),
            ),
            DSwitchRow(
              id: 'device.colorblind',
              title: 'Color-blind-friendly colors',
              subtitle: 'Blue/orange semantic and chart colors',
              value: s.colorBlind,
              onChanged: (v) => patch({'colorBlind': v}),
            ),
            DSwitchRow(
              id: 'device.sounds',
              title: 'Sounds',
              subtitle: 'Chimes, timers and celebrations',
              value: s.sounds,
              onChanged: (v) => patch({'sounds': v}),
            ),
            DSwitchRow(
              id: 'device.haptics',
              title: 'Haptics',
              subtitle: 'Vibration feedback on phones and tablets',
              value: s.haptics,
              onChanged: (v) => patch({'haptics': v}),
            ),
            Padding(
              padding: EdgeInsets.all(t.space.md),
              child: Text('The quick brown fox jumps over the lazy dog. 1234567890', style: t.text.body, maxLines: 2, overflow: TextOverflow.ellipsis, semanticsLabel: 'Text size preview'),
            ),
          ],
        ),
        if (!isPersonal && ref.watch(hasLightSensorProvider).value == true) const _BrightnessGroup(),
        if (ref.watch(mediaVolumeProvider).value case (final level, final max) when max > 0)
          SettingsGroup(
            title: 'Sound',
            footer: 'Chimes, timers and the Toybox play at this volume. The buttons on the device change it too.',
            children: [
              ChoiceRow<double>(
                title: 'Volume',
                idPrefix: 'device.volume',
                options: kVolumeSteps,
                // The step nearest the device's level (its buttons move it too).
                value: kVolumeSteps.map((s) => s.$1).reduce((a, b) => (a - level / max).abs() <= (b - level / max).abs() ? a : b),
                onChanged: (v) async {
                  await setMediaVolume((v * max).round());
                  ref.invalidate(mediaVolumeProvider);
                  // A chime at the new level, so it can be heard.
                  if (v > 0) unawaited(ref.read(effectiveSoundProvider).play(Sfx.reminder));
                },
              ),
            ],
          ),
        SettingsGroup(
          title: 'This device',
          footer: 'Performance tier ${tier.name.toUpperCase()} · role ${deviceRoleLabel(role)}',
          children: [
            if (session.isHub || restricted || !const {DeviceRole.kitchen, DeviceRole.personal}.contains(role))
              DListRow(
                id: 'device.role',
                title: 'Role',
                // A paired admin (including Solo) changes its own role in
                // Settings → Hub → Devices; other displays point at their Hub
                // admin instead of a screen they cannot open (SEC-15, FR-ADM-01).
                subtitle: session.isHub
                    ? !restricted && session.admin
                        ? '${deviceRoleLabel(role)} · change it in Settings → Hub → Devices'
                        : '${deviceRoleLabel(role)} · managed on the Hub’s admin display'
                    : '${deviceRoleLabel(role)} · this layout is not chosen from this display',
                trailing: tid('device.role.value', Text(deviceRoleLabel(role), style: t.text.label)),
              )
            else
              ChoiceRow<String>(
                title: 'Role',
                subtitle: 'Kitchen displays get the full experience; phones the companion layout. Entry and kid-room layouts are still to come.',
                idPrefix: 'device.role',
                // Entry and kid-room templates are M4 milestones (FR-DEV-02/03, UX-16);
                // only offer roles whose layouts exist. Only local demo/Toybox
                // sessions may write the role; Hub roles are Hub-admin-owned.
                options: const [(DeviceRole.kitchen, 'Kitchen'), (DeviceRole.personal, 'Personal')],
                value: isPersonal ? DeviceRole.personal : DeviceRole.kitchen,
                onChanged: (v) async {
                  final ok = await patch(const {}, columns: {'role': v});
                  if (ok) await ref.read(sessionProvider.notifier).set(session.copyWith(role: v));
                },
              ),
            // The activity's orientation is Android's alone (FR-DEV-05).
            if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
              ChoiceRow<String>(
                title: 'Orientation',
                subtitle: isPersonal ? 'Rotate follows your rotation lock' : 'Rotate follows the way the screen is turned',
                idPrefix: 'device.orientation',
                options: const [('auto', 'Rotate'), ('landscape', 'Landscape'), ('portrait', 'Portrait')],
                value: const {'landscape', 'portrait'}.contains(s.orientation) ? s.orientation : 'auto',
                onChanged: (v) => patch(const {}, columns: {'orientation': v}),
              ),
            ChoiceRow<String?>(
              title: 'Effects',
              subtitle: 'Auto picks from this device’s memory and graphics',
              idPrefix: 'device.tier',
              options: const [(null, 'Auto'), ('t1', 'Light'), ('t2', 'Balanced'), ('t3', 'Full')],
              value: s.tierOverride,
              onChanged: (v) => patch(const {}, columns: {'tier_override': v}),
            ),
            // Android's own Settings, where the app runs on Android: the
            // grown-up's way to Wi-Fi, the date and time, other apps.
            if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
              DListRow(
                id: 'device.android',
                title: 'Android settings',
                subtitle: 'Wi-Fi, date and time, apps: the system’s own settings',
                chevron: true,
                onTap: () => _openAndroidSettings(context, ref),
              ),
          ],
        ),
        if (!isPersonal && ref.watch(freeKioskProvider).value != null) const _KioskGroup(),
        // The web app installs as an app of its own (SPEC FR-CMP-01).
        if (kIsWeb) const InstallGroup(),
      ],
    );
  }
}

/// Opens Android's own Settings behind the grown-up PIN: from there anyone
/// could reset the device (SPEC FR-DEV-05). Under FreeKiosk's lock task
/// Android won't start it, so the toast names the way out of the kiosk.
Future<void> _openAndroidSettings(BuildContext context, WidgetRef ref) async {
  if (!await ensureGrownUp(context, ref, reason: 'Android settings')) return;
  final toast = ref.read(toastProvider);
  switch (await openSystemSettings()) {
    case SystemSettingsOpen.opened:
      break;
    case SystemSettingsOpen.locked:
      toast.show('The kiosk keeps other apps closed. Leave FreeKiosk first: five quick taps on the bottom-right corner.', emoji: '🔒', tone: DBannerTone.warning);
    case SystemSettingsOpen.unavailable:
      toast.show('Android’s settings didn’t open on this device', emoji: '⚠️', tone: DBannerTone.warning);
  }
}

/// Brightness from the light sensor (SPEC FR-DSP-02), with what the sensor
/// sees right now so the family can tell it works.
class _BrightnessGroup extends ConsumerWidget {
  const _BrightnessGroup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(deviceSettingsProvider);
    final session = ref.watch(sessionProvider);
    final lux = ref.watch(roomProvider.select((r) => r.lux));
    final level = ref.watch(brightnessProvider);
    Future<void> patch(Map<String, Object?> p) => runSettingsWrite(ref, () => updateDeviceSettings(ref.read(writerProvider), deviceId: session.effectiveDeviceId, current: s, patch: p));
    final now = [
      if (lux != null) 'The room: ${lux < 10 ? lux.toStringAsFixed(1) : lux.round()} lux',
      if (level != null) 'the screen at ${(level * 100).round()} %',
    ].join(' · ');
    return SettingsGroup(
      title: 'Brightness',
      footer: [
        if (s.brightness == 'auto') 'Dims with the room’s light, and lower still for the photo frame and at night.' else 'Android sets it by day; the night clock is always dim.',
        if (now.isNotEmpty) '${now[0].toUpperCase()}${now.substring(1)}.',
      ].join(' '),
      children: [
        ChoiceRow<String>(
          title: 'Brightness',
          idPrefix: 'device.brightness',
          options: const [('auto', 'Follow the room'), ('system', 'Android’s')],
          value: s.brightness == 'system' ? 'system' : 'auto',
          onChanged: (v) => patch({'brightness': v}),
        ),
        if (s.brightness != 'system')
          ChoiceRow<int>(
            title: 'Level',
            idPrefix: 'device.bias',
            options: const [(-1, 'Dimmer'), (0, 'Normal'), (1, 'Brighter')],
            value: s.brightnessBias.clamp(-1, 1),
            onChanged: (v) => patch({'brightnessBias': v}),
          ),
      ],
    );
  }
}

/// FreeKiosk, on frames that run it (SPEC §13.9): whether Dearth can reach
/// it, and restarting the frame.
class _KioskGroup extends ConsumerWidget {
  const _KioskGroup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final status = ref.watch(freeKioskStatusProvider);
    final (link, info) = status.value ?? (FreeKioskLink.unknown, null);
    final subtitle = switch (link) {
      _ when status.isLoading => 'Checking…',
      FreeKioskLink.ok => 'Connected${info?.model == null ? '' : ' · ${info!.model}'} · can turn the screen off at night',
      FreeKioskLink.unauthorized => 'FreeKiosk has another key. Run tool/deploy_frame.sh again and follow its note.',
      FreeKioskLink.unreachable => 'Not answering. Its REST API may be off: run tool/deploy_frame.sh again.',
      FreeKioskLink.unknown => 'Not checked yet',
    };
    return SettingsGroup(
      title: 'Kiosk',
      children: [
        DListRow(
          id: 'device.kiosk',
          title: 'FreeKiosk',
          subtitle: subtitle,
          leading: Icon(Icons.circle, size: 14 * t.scale, color: link == FreeKioskLink.ok ? t.colors.success : t.colors.warning),
          onTap: () => ref.invalidate(freeKioskStatusProvider),
        ),
        if (link == FreeKioskLink.ok)
          DListRow(
            id: 'device.reboot',
            title: 'Restart this frame',
            subtitle: 'Back in about a minute',
            leading: Icon(Icons.restart_alt_rounded, color: t.colors.inkSecondary),
            onTap: () async {
              final ok = await confirmDialog(context, title: 'Restart this frame?', message: 'The screen goes dark for about a minute, then Dearth comes back.', confirmLabel: 'Restart');
              if (!ok) return;
              try {
                await ref.read(freeKioskProvider).value?.reboot();
              } on FreeKioskException catch (e) {
                ref.read(toastProvider).show('FreeKiosk didn’t restart it (${e.link.name})', emoji: '⚠️', tone: DBannerTone.warning);
              }
            },
          ),
      ],
    );
  }
}


/// The own-row "This display" controls of Photo frame & night for a restricted
/// kid-room/custom display (SEC-15). The household-wide photo-frame and night
/// schedule rows are Hub-admin-only, so they are left out and explained.
class RestrictedScreensaverSection extends ConsumerWidget {
  const RestrictedScreensaverSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final device = ref.watch(deviceSettingsProvider);
    final session = ref.watch(sessionProvider);
    final usual = (ref.watch(settingMapProvider(SettingKeys.screensaver))['idleMinutes'] as num?)?.toInt() ?? 5;
    final atNight = !device.nightMode ? 'photos' : (device.nightScreen == 'off' ? 'off' : 'clock');
    Future<void> setDevice(Map<String, Object?> patch) =>
        runSettingsWrite(ref, () => updateDeviceSettings(ref.read(writerProvider), deviceId: session.effectiveDeviceId, current: device, patch: patch));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const DBanner(
          id: 'screensaver.restricted',
          title: 'Shared photo frame and night hours are managed on the Hub’s admin display',
          message: 'You can still change when this display dims and what it shows at night.',
          emoji: '🔒',
        ),
        SizedBox(height: t.space.lg),
        SettingsGroup(
          title: 'This display',
          children: [
            DSwitchRow(
              id: 'device.screensaver',
              title: 'Photo frame when idle',
              value: device.screensaver,
              onChanged: (v) => setDevice({'screensaver': v}),
            ),
            ChoiceRow<int?>(
              title: 'Start after',
              subtitle: 'Usual is $usual min, the same on every display',
              idPrefix: 'device.idle',
              options: const [(null, 'Usual'), (2, '2 min'), (5, '5 min'), (10, '10 min'), (30, '30 min')],
              value: device.idleMinutes,
              onChanged: (v) => setDevice({'idleMinutes': v}),
            ),
            ChoiceRow<String>(
              title: 'At night',
              subtitle: switch (atNight) {
                'photos' => 'The photo frame, as by day',
                'clock' => 'A dim, warm clock during the night schedule',
                _ => 'The screen off during the night schedule; timers and reminders still turn it on',
              },
              idPrefix: 'device.atnight',
              options: const [('photos', 'Photos'), ('clock', 'Dim clock'), ('off', 'Screen off')],
              value: atNight,
              onChanged: (v) => setDevice(v == 'photos' ? {'nightMode': false} : {'nightMode': true, 'nightScreen': v}),
            ),
            if (device.nightMode && ref.watch(hasLightSensorProvider).value == true)
              DSwitchRow(
                id: 'device.darkroom',
                title: 'Night clock when the room goes dark',
                subtitle: 'After two minutes of dark; the light coming back wakes it',
                value: device.darkRoomNight,
                onChanged: (v) => setDevice({'darkRoomNight': v}),
              ),
            DSwitchRow(
              id: 'device.keepawake',
              title: 'Keep the screen on',
              value: device.keepAwake,
              onChanged: (v) => setDevice({'keepAwake': v}),
            ),
            DSwitchRow(
              id: 'device.toddlerlock',
              title: 'Toddler lock',
              subtitle: 'Pin this display to the Toybox; a grown-up corner exits',
              value: device.toddlerLock,
              onChanged: (v) {
                setDevice({'toddlerLock': v});
                // The corner must ask for a PIN even if Settings was just
                // unlocked; only a fresh PIN exits toddler lock (SPEC §9.3).
                if (v) ref.read(grownUpProvider.notifier).lock();
              },
            ),
          ],
        ),
      ],
    );
  }
}
