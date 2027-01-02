import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/destinations.dart';
import '../../app/grown_up.dart';
import '../../core/data/household.dart';
import '../../core/providers.dart';
import '../../core/update/updater.dart';

import 'sections/about_section.dart';
import 'sections/calendars_section.dart';
import 'sections/device_section.dart';
import 'sections/home_assistant_section.dart';
import 'sections/household_section.dart';
import 'sections/hub_section.dart';
import 'sections/kids_section.dart';
import 'sections/lists_section.dart';
import 'sections/people_section.dart';
import 'sections/photos_section.dart';
import 'sections/recipes_section.dart';
import 'sections/screensaver_section.dart';
import 'sections/toybox_section.dart';
import 'sections/updates_section.dart';
import 'sections/weather_section.dart';

/// The headings Settings groups its sections under (SPEC FR-SET-03): the
/// family, this screen, the services the Hub talks to, and the system.
enum SettingsGroupKind {
  family('Family'),
  display('This display'),
  services('Connected services'),
  system('System');

  const SettingsGroupKind(this.label);
  final String label;
}

/// A settings section (SPEC FR-SET-03). [keywords] are the settings inside
/// it, for the search box.
class SettingsSection {
  const SettingsSection(this.id, this.group, this.title, this.subtitle, this.icon, this.builder, {this.keywords = const []});
  final String id;
  final SettingsGroupKind group;
  final String title;
  final String subtitle;
  final IconData icon;
  final WidgetBuilder builder;
  final List<String> keywords;

  /// The keywords [query] matched (every word must match something), or
  /// null when the section doesn't match. A title or subtitle match
  /// returns an empty list.
  List<String>? match(String query) {
    final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return const [];
    final hits = <String>[];
    for (final w in words) {
      if (title.toLowerCase().contains(w) || subtitle.toLowerCase().contains(w)) continue;
      final k = keywords.where((k) => k.toLowerCase().contains(w)).toList();
      if (k.isEmpty) return null;
      for (final x in k) {
        if (!hits.contains(x)) hits.add(x);
      }
    }
    return hits;
  }
}

/// The sections a Toybox-only device shows (SPEC §7.2): there is nothing
/// else on it to set up.
const List<String> kToyboxOnlySettings = ['toybox', 'people', 'device', 'screensaver', 'hub', 'updates', 'about'];

/// Settings sections a restricted kid-room/custom display may open (SEC-15):
/// its own display preferences and the read-only/admin-managed views. The
/// household tables and Hub routers it cannot write stay out of reach.
const Set<String> kRestrictedSettingsSections = {'people', 'toybox', 'device', 'screensaver', 'updates', 'about'};

/// Whether this paired display has the restricted kid-room/custom write
/// profile (SEC-15). Demo and Toybox-only sessions have no Hub role, so the
/// local Mutator is unrestricted and this is false.
final restrictedWriteRoleProvider = Provider<bool>((ref) {
  final session = ref.watch(sessionProvider);
  if (!session.isHub) return false;
  return isRestrictedRole(ref.watch(effectiveRoleProvider));
});

/// Whether adult PIN hashes are withheld from this display (SEC-3):
/// kid-room and custom devices never receive them, so a missing hash says
/// nothing about whether a PIN is set.
final pinHashesWithheldProvider = Provider<bool>((ref) {
  final session = ref.watch(sessionProvider);
  if (!session.isHub) return false;
  return isRestrictedRole(ref.watch(effectiveRoleProvider));
});

/// Runs a synced Settings write from an async handler: a local ACL refusal
/// (StateError from the role-checked Mutator, SEC-15) becomes a clear toast
/// instead of an unhandled async exception.
Future<bool> runSettingsWrite(WidgetRef ref, Future<void> Function() write) async {
  try {
    await write();
    return true;
  } on StateError {
    ref.read(toastProvider).show('Only a Hub admin display can change that setting', emoji: '🔒', tone: DBannerTone.warning);
    return false;
  }
}

final List<SettingsSection> kSettingsSections = [
  SettingsSection('household', SettingsGroupKind.family, 'Household', 'Name, location, time zone, formats', Icons.home_rounded, (_) => const HouseholdSection(),
      keywords: const ['Name', 'Location', 'Address', 'ZIP code', 'Time zone', 'Units', 'Celsius', 'Fahrenheit', 'Metric', 'Week starts on', 'Clock', '24-hour clock']),
  SettingsSection('people', SettingsGroupKind.family, 'People', 'Family members, colors, PINs', Icons.people_alt_rounded, (_) => const PeopleSection(),
      keywords: const ['Family', 'Kids', 'Grown-ups', 'Colors', 'Faces', 'Photos', 'Birthdays', 'Grown-up PIN', 'Buddy', 'Stage', 'Nickname']),
  SettingsSection('kids', SettingsGroupKind.family, 'Kids & chores', 'Chores, routines, rewards', Icons.child_care_rounded, (_) => const KidsSection(),
      keywords: const ['Chores', 'Routines', 'Rewards', 'Stars', 'Stickers', 'Reward jar', 'Star goal', 'Approval']),
  SettingsSection('toybox', SettingsGroupKind.family, 'Toybox', 'What they play, games, time and levels', Icons.toys_rounded, (_) => const ToyboxSection(),
      keywords: const ['Games', 'Time limit', 'Opening hours', 'Bedtime', 'Game volume', 'Levels', 'This week', 'Skills', 'Mastered', 'Not tried yet']),
  SettingsSection('device', SettingsGroupKind.display, 'Screen & sound', 'Theme, size, volume, role', Icons.tablet_mac_rounded, (_) => const DeviceSection(),
      keywords: ['Theme', 'Dark', 'Evening', 'Size', 'Text size', 'Viewing distance', 'Reduce motion', 'Animations', 'High contrast', 'Color-blind', 'Sounds', 'Haptics', 'Toddler lock', 'Toddler', 'Privacy', 'Guest', 'Screen size', 'Diagonal', 'Brightness', 'Light sensor', 'Dimmer', 'Brighter', 'Volume',
        'Sound', 'Role', 'Orientation', 'Rotate', 'Effects', 'Performance', 'Android settings', 'Wi-Fi', 'FreeKiosk', 'Kiosk', 'Restart this frame',
        if (kIsWeb) ...['Install as an app', 'Desktop', 'Home screen']]),
  SettingsSection('screensaver', SettingsGroupKind.display, 'Photo frame & night', 'When it starts, what it shows, night hours', Icons.nightlight_round, (_) => const ScreensaverSection(),
      keywords: const ['Screensaver', 'Idle', 'Start after', 'Each photo', 'Clock and date', 'Current weather', 'Next event', 'Captions', 'Pan and zoom', 'At night', 'Night clock', 'Night schedule', 'Screen off', 'Room goes dark', 'Keep the screen on', 'Dim']),
  SettingsSection('calendars', SettingsGroupKind.services, 'Calendars', 'Google, subscriptions, birthdays', Icons.calendar_month_rounded, (_) => const CalendarsSection(),
      keywords: const ['Google Calendar', 'Google sign-in', 'OAuth client', 'Subscribe', 'ICS', 'webcal', 'School calendar', 'Family calendar', 'Birthdays', 'Holidays', 'Family days', 'Colors']),
  SettingsSection('photos', SettingsGroupKind.services, 'Photos', 'Shared albums, folders and Google Photos', Icons.photo_library_rounded, (_) => const PhotosSection(),
      keywords: const ['Amazon Photos', 'Shared album', 'Folder', 'NAS', 'Photo sources']),
  SettingsSection('lists', SettingsGroupKind.services, 'Lists', 'Sync with Google Tasks', Icons.checklist_rounded, (_) => const ListsSection(),
      keywords: const ['Google Tasks', 'Shopping list', 'To-do']),
  SettingsSection('recipes', SettingsGroupKind.services, 'Recipes', 'Where searches look', Icons.restaurant_menu_rounded, (_) => const RecipesSection(),
      keywords: const ['Recipe sources', 'Spoonacular', 'TheMealDB', 'Tasty', 'RecipeAPI', 'API keys']),
  SettingsSection('weather', SettingsGroupKind.services, 'Weather', 'Forecast updates, your own station', Icons.wb_sunny_rounded, (_) => const WeatherSection(),
      keywords: const ['Forecast', 'Weather updates', 'Weather Underground', 'Weather station', 'API key']),
  SettingsSection('home_assistant', SettingsGroupKind.services, 'Home Assistant', 'Doorbell pop-up', Icons.doorbell_rounded, (_) => const HomeAssistantSection(),
      keywords: const ['Doorbell', 'Camera', 'Long-lived token', 'dearth_doorbell', 'Smart home', 'HA']),
  SettingsSection('hub', SettingsGroupKind.system, 'Hub & devices', 'How this device runs, other screens', Icons.hub_rounded, (_) => const HubSection(),
      keywords: const ['Sync', 'Pairing', 'Devices', 'Enrollment code', 'Backups', 'Back up now', 'On its own', 'Move to a Hub', 'Demo', 'Toybox mode', 'Disconnect']),
  SettingsSection('updates', SettingsGroupKind.system, 'Updates', 'New versions of the app and the Hub', Icons.system_update_rounded, (_) => const UpdatesSection(),
      keywords: const ['Update', 'Install', 'New version', 'Release', 'Nightly', 'GitHub']),
  SettingsSection('about', SettingsGroupKind.system, 'About', 'Version and licenses', Icons.info_outline_rounded, (_) => const AboutSection(),
      keywords: const ['Version', 'Licenses', 'Source code']),
];

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key, this.section});
  final String? section;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    // Watch only the fields this screen renders: pointer activity calls
    // touch() and rewrites the unlocked state on every tap (T1 perf).
    final gate = ref.watch(grownUpProvider.select((s) => (s.policyLoaded, s.pinResetRequired, s.policyError, s.restoreInProgress)));
    // Unreadable policy storage fails closed with a retry, never the reset
    // panel or an open gate (SEC-2/OPS-9).
    if (gate.$1 && gate.$3) {
      return screenTid(
        'screen.settings.locked',
        Center(
          child: Padding(
            padding: EdgeInsets.all(t.pageMargin),
            child: DEmptyState(
              id: 'settings.locked',
              emoji: '🔒',
              title: 'Settings are locked',
              message: 'Couldn’t read the grown-up settings. Try again.',
              action: DButton(
                label: 'Try again',
                id: 'settings.policyRetry',
                onPressed: () => ref.read(grownUpProvider.notifier).retryPolicy(),
              ),
            ),
          ),
        ),
      );
    }
    // A Solo restore has no adult PIN until one is set here (OPS-5): show the
    // setup panel only once the persisted policy is loaded and confirms a
    // restore is required. While loading or after an unreadable policy
    // store, fall through to the ordinary locked/loading gate instead of an
    // active reset pad that could overwrite an existing adult PIN.
    if (gate.$1 && gate.$2 && !gate.$4) {
      return const _PinResetPanel();
    }
    // Settings are the household's controls: a wall display asks for a
    // grown-up before showing them (SEC-6/UX-1). Loading/error fails closed.
    // While a restore is replacing the replica the gate providers stay closed
    // (restoreInProgress), but the section that started the restore remains
    // mounted so its progress and completion toast are preserved.
    if (!gate.$1 || (!ref.watch(grownUpOpenProvider) && !(gate.$4 && !gate.$2))) {
      return screenTid(
        'screen.settings.locked',
        Center(
          child: Padding(
            padding: EdgeInsets.all(t.pageMargin),
            child: DEmptyState(
              id: 'settings.locked',
              emoji: '🔒',
              title: 'Settings are locked',
              message: 'Enter a grown-up PIN to change household or display settings.',
              action: DButton(
                label: 'Unlock settings',
                id: 'settings.unlock',
                onPressed: () => ensureGrownUp(context, ref, reason: 'Settings need a grown-up'),
              ),
            ),
          ),
        ),
      );
    }
    final wide = !t.isPhone && MediaQuery.sizeOf(context).width >= 1000 * t.scale;
    final sessionInfo = ref.watch(sessionProvider.select((s) => (s.isToybox, s.admin, s.isHub)));
    final toyboxOnly = sessionInfo.$1;
    // An admin display keeps Hub & devices reachable even on a restricted
    // role so the sole admin/Solo display can always change its role back.
    final allowAdminHub = sessionInfo.$2 && sessionInfo.$3;
    final restricted = ref.watch(restrictedWriteRoleProvider);
    // Updates where the app installs them (Android), or for the Hub.
    final updates = ref.watch(appUpdaterProvider.select((u) => u.phase != UpdatePhase.unsupported)) || ref.watch(sessionProvider.select(showsHubUpdates));
    final sections = [
      for (final s in kSettingsSections)
        if ((!toyboxOnly || kToyboxOnlySettings.contains(s.id)) && (!restricted || kRestrictedSettingsSections.contains(s.id) || (allowAdminHub && s.id == 'hub')) && (s.id != 'updates' || updates)) s,
    ];
    final current = sections.where((s) => s.id == widget.section).firstOrNull ?? (wide ? sections.first : null);
    final query = _query.text.trim();
    // While searching, the sections that match, each with the settings it matched.
    final shown = [
      for (final s in sections)
        if (s.match(query) case final hits?) (s, hits),
    ];

    final list = ListView(
      padding: EdgeInsets.zero,
      children: [
        DPageHeader(
          title: 'Settings',
          // No navigation bar on a Toybox-only device: the way back to the games.
          leading: toyboxOnly ? DIconButton(icon: Icons.arrow_back_rounded, label: 'Back to the Toybox', id: 'settings.toybox', tone: DButtonTone.ghost, onPressed: () => context.go('/toybox')) : null,
        ),
        SizedBox(height: t.space.md),
        DTextField(
          id: 'settings.search',
          controller: _query,
          hint: 'Search settings',
          prefix: Icon(Icons.search_rounded, color: t.colors.inkTertiary, size: t.iconMd),
          suffix: query.isEmpty
              ? null
              : DIconButton(
                  icon: Icons.close_rounded,
                  label: 'Clear the search',
                  id: 'settings.search.clear',
                  tone: DButtonTone.ghost,
                  onPressed: () => setState(_query.clear),
                ),
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
        ),
        SizedBox(height: t.space.sm),
        if (restricted) ...[
          const RestrictedSettingsBanner(),
          SizedBox(height: t.space.sm),
        ],
        if (shown.isEmpty)
          Padding(
            padding: EdgeInsets.all(t.space.md),
            child: tid('settings.search.none', Text('Nothing in Settings matches “$query”', style: t.text.body.copyWith(color: t.colors.inkSecondary))),
          ),
        for (final (i, (s, hits)) in shown.indexed) ...[
          // Headings only for the full list: search results are few.
          if (query.isEmpty && (i == 0 || shown[i - 1].$1.group != s.group))
            Padding(
              padding: EdgeInsets.fromLTRB(t.space.md, i == 0 ? t.space.sm : t.space.lg, t.space.md, t.space.xs),
              child: tid('settings.group.${s.group.name}', Text(s.group.label.toUpperCase(), style: t.text.overline)),
            ),
          Padding(
            padding: EdgeInsets.only(bottom: t.space.xxs),
            child: _NavRow(section: s, hits: hits, selected: s == current, wide: wide, onTap: () => context.go('/settings/${s.id}')),
          ),
        ],
      ],
    );

    if (!wide) {
      if (current == null) return screenTid('screen.settings', Padding(padding: EdgeInsets.all(t.pageMargin), child: list));
      return screenTid(
        'screen.settings.${current.id}',
        ListView(
          padding: EdgeInsets.all(t.pageMargin),
          children: [
            DPageHeader(
              title: current.title,
              leading: DIconButton(icon: Icons.arrow_back_rounded, label: 'Settings', id: 'settings.back', tone: DButtonTone.ghost, onPressed: () => context.go('/settings')),
            ),
            if (restricted) ...[SizedBox(height: t.space.md), const RestrictedSettingsBanner(), SizedBox(height: t.space.lg)] else SizedBox(height: t.space.lg),
            _sectionBody(context, current, restricted),
          ],
        ),
      );
    }
    return screenTid(
      'screen.settings',
      Padding(
        padding: EdgeInsets.all(t.pageMargin),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: 380 * t.scale, child: list),
            SizedBox(width: t.gutter),
            Expanded(
              child: DCard(
                padding: EdgeInsets.zero,
                child: ListView(
                  key: ValueKey(current!.id),
                  padding: EdgeInsets.all(t.space.xl),
                  children: [
                    tid('settings.section.${current.id}', Text(current.title, style: t.text.h2)),
                    SizedBox(height: t.space.lg),
                    _sectionBody(context, current, restricted),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _sectionBody(BuildContext context, SettingsSection section, bool restricted) {
  if (restricted && section.id == 'screensaver') return const RestrictedScreensaverSection();
  return section.builder(context);
}

/// Shown atop Settings for a restricted display (SEC-15): explains why most
/// household controls are absent and where to change them. On Solo (and for
/// an admin display) the copy points at the Hub & devices section this
/// display can actually open, not a nonexistent second admin display.
class RestrictedSettingsBanner extends ConsumerWidget {
  const RestrictedSettingsBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = ref.watch(sessionProvider.select((s) => (s.isSolo, s.admin, s.isHub)));
    final solo = info.$1;
    final adminHub = info.$2 && info.$3;
    if (solo) {
      return const DBanner(
        id: 'settings.restricted',
        title: 'This display is set to a restricted role',
        message: 'A grown-up can open Hub & devices to change this display’s role back, or change its look, sound and accessibility settings here.',
        emoji: '🔒',
      );
    }
    if (adminHub) {
      return const DBanner(
        id: 'settings.restricted',
        title: 'Household settings are limited for this display role',
        message: 'A grown-up can open Hub & devices to change this display’s role, or change its look, sound and accessibility settings here.',
        emoji: '🔒',
      );
    }
    return const DBanner(
      id: 'settings.restricted',
      title: 'Household settings are managed on the Hub’s admin display',
      message: 'This display can still change its own look, sound and accessibility settings.',
      emoji: '🔒',
    );
  }
}

/// A section in the list: its icon, title, and what it holds (or, while
/// searching, the settings in it that matched).
class _NavRow extends StatelessWidget {
  const _NavRow({required this.section, required this.hits, required this.selected, required this.wide, required this.onTap});
  final SettingsSection section;
  final List<String> hits;
  final bool selected;
  final bool wide;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final s = section;
    final lit = wide && selected;
    return DPressable(
      id: 'settings.nav.${s.id}',
      selected: selected,
      onTap: onTap,
      semanticLabel: hits.isEmpty ? s.title : '${s.title}: ${hits.join(', ')}',
      excludeSemantics: true,
      borderRadius: t.radius.card,
      child: DAnimatedBox(
        padding: EdgeInsets.symmetric(horizontal: t.space.md, vertical: t.space.sm),
        decoration: BoxDecoration(color: lit ? t.colors.accentTint : null, borderRadius: t.radius.card),
        child: Row(
          children: [
            Icon(s.icon, color: lit ? t.colors.accent : t.colors.inkSecondary, size: t.iconMd),
            SizedBox(width: t.space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.title, style: t.text.bodyStrong),
                  Text(hits.isEmpty ? s.subtitle : hits.join(' · '), style: t.text.caption, maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
            if (!wide) Icon(Icons.chevron_right_rounded, color: t.colors.inkTertiary),
          ],
        ),
      ),
    );
  }
}

/// A labeled group inside a section.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, required this.title, required this.children, this.footer});
  final String title;
  final List<Widget> children;
  final String? footer;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: t.space.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title.toUpperCase(), style: t.text.overline),
          SizedBox(height: t.space.sm),
          DecoratedBox(
            decoration: BoxDecoration(color: t.colors.surfaceSunken.withValues(alpha: 0.6), borderRadius: t.radius.card),
            child: Padding(padding: EdgeInsets.symmetric(vertical: t.space.xs), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children)),
          ),
          if (footer != null) ...[SizedBox(height: t.space.xs), Text(footer!, style: t.text.caption)],
        ],
      ),
    );
  }
}

/// After a Solo backup restore there is no grown-up PIN: set one before
/// Settings can open (OPS-5). Two entries confirm it, then Settings unlocks.
/// A child-only/archived-adult backup cannot set a PIN, so the panel says so
/// and offers to add a grown-up profile instead of blaming the PIN.
class _PinResetPanel extends ConsumerStatefulWidget {
  const _PinResetPanel();

  @override
  ConsumerState<_PinResetPanel> createState() => _PinResetPanelState();
}

class _PinResetPanelState extends ConsumerState<_PinResetPanel> {
  final _name = TextEditingController();
  String? _first;
  String? _error;
  bool _busy = false;
  bool _recoveringExisting = false;

  static bool _isAdult(Profile p) => p.role == ProfileRole.adult || p.role == ProfileRole.caregiver;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<bool> _submit(String pin) async {
    if (_first == null) {
      setState(() {
        _first = pin;
        _error = null;
      });
      return true;
    }
    if (pin != _first) {
      setState(() {
        _first = null;
        _error = 'Those PINs didn’t match. Choose it again.';
      });
      return false;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final people = ref.read(profilesProvider).value ?? const <Profile>[];
    final hasAdult = people.any(_isAdult);
    final c = ref.read(grownUpProvider.notifier);
    bool ok = false;
    String? failure;
    if (!hasAdult) {
      final name = _name.text.trim();
      if (name.isEmpty) {
        if (mounted) {
          setState(() {
            _busy = false;
            _first = null;
            _error = 'Enter the grown-up’s name first.';
          });
        }
        return false;
      }
      try {
        final w = ref.read(writerProvider);
        await w.create('profiles', {
          'name': name,
          'role': ProfileRole.adult,
          'color': 0,
          'emoji': '🧑',
          'sort_key': sortKeyAfter(people.lastOrNull?.sortKey),
        });
      } on StateError {
        failure = 'Couldn’t add a grown-up on this display. Restore a backup with a grown-up profile instead.';
      } on Object {
        failure = 'Couldn’t add a grown-up. Try again, or restore a backup with a grown-up profile.';
      }
    }
    if (failure == null) {
      try {
        ok = await c.setNewPinAfterRestore(pin);
      } on StateError {
        ok = false;
      } on Object {
        ok = false;
      }
      if (!ok) {
        final current = ref.read(profilesProvider).value ?? const <Profile>[];
        final adultHasPin = current.any((p) => _isAdult(p) && p.pinHash != null && p.pinHash!.trim().isNotEmpty);
        failure = adultHasPin
            ? 'This household already has a grown-up PIN. Use that PIN to unlock Settings, or restore a backup without one.'
            : hasAdult
                ? 'Couldn’t set the PIN. Choose a 4–6 digit PIN and try again, or restore a backup with a grown-up profile.'
                : 'Couldn’t set the PIN for the new grown-up. Try again, or restore a backup with a grown-up profile.';
      }
    }
    if (!mounted) return false;
    if (!ok) {
      setState(() {
        _busy = false;
        _first = null;
        _error = failure;
      });
      return false;
    }
    final toast = ref.read(toastProvider);
    final unlocked = await c.unlock(pin);
    if (!unlocked) {
      const message = 'Couldn’t unlock Settings. Enter your PIN to try again.';
      toast.show(message, emoji: '⚠️', tone: DBannerTone.warning);
      if (mounted) {
        setState(() {
          _busy = false;
          _first = null;
          _error = message;
        });
      }
      return false;
    }
    if (mounted) setState(() => _busy = false);
    return true;
  }

  Future<bool> _submitExistingPin(String pin) async {
    if (_busy) return false;
    setState(() {
      _busy = true;
      _error = null;
    });
    var ok = false;
    try {
      ok = await ref.read(grownUpProvider.notifier).recoverPinResetWithExistingPin(pin);
    } on Object {
      ok = false;
    }
    if (!mounted) return false;
    setState(() {
      _busy = false;
      // The pad itself shows the lockout countdown and the controller's
      // failureMessage; never overwrite a lockout with a generic wrong-PIN
      // error above it.
      _error = null;
    });
    return ok;
  }

  Future<void> _retrySync() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(grownUpProvider.notifier).retryPolicy();
    } on Object {
      // The controller fails closed; the panel stays with retry.
    }
    if (!mounted) return;
    setState(() => _busy = false);
  }

  /// Unconfirmed stray-flag case may leave the reset panel without a PIN: a
  /// confirmed restore or a child-only recovered household instead uses the
  /// PIN-verified recovery path (OPS-9/SEC-1).
  Future<void> _useExistingPin() async {
    if (_busy) return;
    if (ref.read(grownUpProvider).pinResetConfirmed) {
      setState(() {
        _recoveringExisting = true;
        _error = null;
      });
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(grownUpProvider.notifier).clearPinResetRequired();
    } on Object {
      // Memory clears the flag; persistence is best effort.
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (context.mounted) context.go('/settings/hub');
  }

  /// Recovery-scoped "Restore another backup": keeps the PIN-reset gate set
  /// and only offers the backup picker; selecting one re-runs the restore and
  /// still ends on this panel with a fresh PIN required.
  Future<void> _restoreAnother() async {
    if (_busy) return;
    final api = ref.read(hubApiProvider);
    if (api == null) {
      setState(() => _error = 'Restoring needs the household’s Hub to be running.');
      return;
    }
    final picked = await pickSoloBackup(context, ref);
    if (picked == null || !mounted) return;
    final ok = await confirmSoloRestore(context);
    if (!ok || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _first = null;
      _recoveringExisting = false;
    });
    final outcome = await restoreSoloBackupFile(context, ref, api, picked, alreadyReset: true);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (outcome.error != null) _error = outcome.error;
    });
  }

  Widget _restoreAnotherButton() => DButton(
        label: 'Restore another backup',
        id: 'settings.pinreset.restore',
        tone: DButtonTone.ghost,
        expand: true,
        onPressed: _restoreAnother,
      );

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final profiles = ref.watch(profilesProvider);
    final state = ref.watch(grownUpProvider);
    final confirmed = state.pinResetConfirmed;
    final syncPending = state.pinResetSyncPending;
    final people = profiles.value;
    final hasAdult = people != null && people.any(_isAdult);
    final adultHasPin = people != null && people.any((p) => _isAdult(p) && p.pinHash != null && p.pinHash!.trim().isNotEmpty);
    // A Solo confirmed restore's local adult PIN may still be the stale
    // pre-restore placeholder until the Hub refresh completes; never offer
    // that as an existing-PIN shortcut, keep the new-PIN pad (whose submit
    // refreshes the authoritative replica first).
    final solo = ref.watch(sessionProvider.select((s) => s.isSolo));
    final showExistingPin = adultHasPin && (!confirmed || !solo);
    final title = syncPending
        ? 'Checking the restored household'
        : showExistingPin
            ? 'This household already has a grown-up PIN'
            : people == null || hasAdult
                ? 'Set a grown-up PIN for the restored household'
                : 'This restored backup has no grown-up profile';
    final message = syncPending
        ? 'Couldn’t check the restored household with this device’s Hub yet. Make sure the household’s Hub is running, then try again or restore another backup.'
        : showExistingPin
            ? 'Use the existing grown-up PIN to unlock Settings, or restore another backup.'
            : people == null || hasAdult
                ? 'The restored backup has no grown-up PIN. Choose a 4–6 digit PIN so grown-ups can unlock Settings, approvals and deletes on this device.'
                : 'Add a grown-up below to choose a PIN and protect Settings, or restore a different backup that includes a grown-up profile.';
    return screenTid(
      'settings.pinreset',
      Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(t.pageMargin),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 560 * t.scale),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DBanner(title: title, message: message, emoji: '🔐'),
                SizedBox(height: t.space.lg),
                if (_error != null) ...[
                  tid('settings.pinreset.error', Text(_error!, style: t.text.caption.copyWith(color: t.colors.danger))),
                  SizedBox(height: t.space.sm),
                ],
                if (people == null)
                  Padding(padding: EdgeInsets.all(t.space.lg), child: const Center(child: CircularProgressIndicator()))
                else if (_busy)
                  Padding(padding: EdgeInsets.all(t.space.lg), child: const Center(child: CircularProgressIndicator()))
                else if (syncPending) ...[
                  tid(
                    'settings.pinreset.syncpending',
                    Text(
                      'Sync isn’t ready to verify the restored household yet. Try again once the Hub is running.',
                      style: t.text.body.copyWith(color: t.colors.inkSecondary),
                    ),
                  ),
                  SizedBox(height: t.space.md),
                  DButton(
                    label: 'Try again',
                    id: 'settings.pinreset.retry',
                    tone: DButtonTone.outline,
                    expand: true,
                    onPressed: _retrySync,
                  ),
                  SizedBox(height: t.space.sm),
                  _restoreAnotherButton(),
                ] else if (showExistingPin) ...[
                  tid(
                    'settings.pinreset.existingpin',
                    Text(
                      'This household already has a grown-up PIN. Use it to unlock Settings, or restore a backup without one.',
                      style: t.text.body.copyWith(color: t.colors.inkSecondary),
                    ),
                  ),
                  SizedBox(height: t.space.md),
                  if (_recoveringExisting) ...[
                    tid(
                      'settings.pinreset.existingpad',
                      DPinPad(
                        subtitle: 'Enter the existing grown-up PIN',
                        minLength: 4,
                        maxLength: 6,
                        lockedUntil: state.lockedUntilMs > 0 ? DateTime.fromMillisecondsSinceEpoch(state.lockedUntilMs) : null,
                        now: ref.watch(appClockProvider).now,
                        onSubmit: _submitExistingPin,
                        failureMessage: () {
                          final error = ref.read(grownUpProvider.notifier).unlockError;
                          return error == null ? null : 'Couldn’t reach the Hub. Try again.';
                        },
                      ),
                    ),
                    SizedBox(height: t.space.sm),
                  ],
                  DButton(
                    label: 'Use the existing PIN',
                    id: 'settings.pinreset.useExisting',
                    tone: DButtonTone.outline,
                    expand: true,
                    onPressed: _recoveringExisting ? null : _useExistingPin,
                  ),
                  SizedBox(height: t.space.sm),
                  _restoreAnotherButton(),
                ] else ...[
                  if (!hasAdult) ...[
                    tid(
                      'settings.pinreset.noadult',
                      Text(
                        'No grown-up is in this restored household. Add one here, then choose a PIN.',
                        style: t.text.body.copyWith(color: t.colors.inkSecondary),
                      ),
                    ),
                    SizedBox(height: t.space.md),
                    DTextField(id: 'settings.pinreset.name', controller: _name, hint: 'Grown-up’s name'),
                    SizedBox(height: t.space.md),
                  ],
                  tid(
                    'settings.pinreset.pad',
                    DPinPad(
                      subtitle: _first == null ? 'Choose a 4–6 digit PIN' : 'Enter it again',
                      minLength: 4,
                      maxLength: 6,
                      onSubmit: _submit,
                    ),
                  ),
                  SizedBox(height: t.space.md),
                  _restoreAnotherButton(),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A row with a trailing segmented choice.
class ChoiceRow<T> extends StatelessWidget {
  const ChoiceRow({super.key, required this.title, required this.options, required this.value, required this.onChanged, this.subtitle, this.idPrefix});
  final String title;
  final String? subtitle;
  final List<(T, String)> options;
  final T value;
  final ValueChanged<T> onChanged;
  final String? idPrefix;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final seg = DSegmented<T>(options: options, value: value, onChanged: onChanged, dense: !t.isWall, idPrefix: idPrefix);
    if (t.isPhone) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: t.space.md, vertical: t.space.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: t.text.body.copyWith(fontWeight: FontWeight.w600)),
            if (subtitle != null) Text(subtitle!, style: t.text.caption),
            SizedBox(height: t.space.xs),
            SingleChildScrollView(scrollDirection: Axis.horizontal, child: seg),
          ],
        ),
      );
    }
    return DListRow(title: title, subtitle: subtitle, trailing: seg);
  }
}

/// Where an API key comes from, a field to paste it, and Save (or Remove):
/// pops ('save', key) or ('remove', ''). It owns its text controller, which
/// outlives the sheet's closing animation.
class KeySheet extends StatefulWidget {
  const KeySheet({super.key, required this.idPrefix, required this.help, required this.canRemove});
  final String idPrefix;
  final String help;
  final bool canRemove;

  @override
  State<KeySheet> createState() => _KeySheetState();
}

class _KeySheetState extends State<KeySheet> {
  final _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(widget.help, style: t.text.body),
        SizedBox(height: t.space.md),
        DTextField(id: '${widget.idPrefix}.input', controller: _input, hint: 'Paste the key', autofocus: true),
        SizedBox(height: t.space.lg),
        DButton(label: 'Save', expand: true, id: '${widget.idPrefix}.save', onPressed: () => Navigator.of(context).pop(('save', _input.text.trim()))),
        if (widget.canRemove) ...[
          SizedBox(height: t.space.sm),
          DButton(label: 'Remove the key', expand: true, tone: DButtonTone.outline, id: '${widget.idPrefix}.remove', onPressed: () => Navigator.of(context).pop(('remove', ''))),
        ],
      ],
    );
  }
}
