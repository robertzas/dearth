import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../core/data/household.dart';
import '../core/providers.dart';
import '../core/sync/hub_api.dart';
import '../features/calendar/calendar_screen.dart';
import '../features/home/home_screen.dart';
import '../features/kids/kids_screen.dart';
import '../features/lists/lists_screen.dart';
import '../features/meals/meals_screen.dart';
import '../features/onboarding/onboarding_screen.dart';
import '../features/onboarding/unpaired_screen.dart';
import '../features/photos/photos_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/toybox/toybox_screen.dart';
import '../features/weather/weather_screen.dart';
import 'destinations.dart';
import 'shell.dart';

/// Routes (hash URLs on web, so any static host works). Unpaired devices
/// land on onboarding; everything else lives in the navigation shell.
final routerProvider = Provider<GoRouter>((ref) {
  final ready = ValueNotifier<bool>(ref.read(sessionProvider).isReady);
  ref.listen(sessionProvider.select((s) => s.isReady), (_, v) => ready.value = v);
  final toybox = ValueNotifier<bool>(ref.read(sessionProvider).isToybox);
  ref.listen(sessionProvider.select((s) => s.isToybox), (_, v) => toybox.value = v);
  // A paired session whose secure token cannot be read is not "unpaired":
  // offer retry/explicit erase before onboarding can wipe local data (SEC-9).
  final storageIssue = ValueNotifier<bool>(ref.read(sessionProvider).storageIssue != null);
  ref.listen(sessionProvider.select((s) => s.storageIssue != null), (_, v) => storageIssue.value = v);
  final toddlerLock = ValueNotifier<bool>(ref.read(deviceSettingsProvider).toddlerLock);
  ref.listen(deviceSettingsProvider.select((s) => s.toddlerLock), (_, v) => toddlerLock.value = v);
  // Kid-room/custom Hub displays are pinned to the Toybox (SPEC §9.2); direct
  // routes redirect, except the Toybox and Settings (which asks for a PIN).
  bool restrictedRole() {
    final s = ref.read(sessionProvider);
    if (!s.isHub) return false;
    return isRestrictedRole(ref.read(effectiveRoleProvider));
  }

  final restricted = ValueNotifier<bool>(restrictedRole());
  ref.listen(sessionProvider.select((s) => (s.mode, s.role, s.admin, s.token, s.hubUrl)), (_, _) => restricted.value = restrictedRole());
  ref.listen(effectiveRoleProvider, (_, _) => restricted.value = restrictedRole());
  // The Hub turned this device away (SPEC §9.2): one screen says so.
  final unpaired = ValueNotifier<bool>(ref.read(hubUnpairedProvider));
  ref.listen(hubUnpairedProvider, (_, v) => unpaired.value = v);

  final router = GoRouter(
    initialLocation: '/',
    refreshListenable: Listenable.merge([ready, toybox, storageIssue, unpaired, toddlerLock, restricted]),
    redirect: (context, state) {
      final at = state.matchedLocation;
      final onWelcome = at == '/welcome';
      final onRecover = at == '/recover';
      if (storageIssue.value) return onRecover ? null : '/recover';
      if (onRecover) return ready.value ? '/' : '/welcome';
      if (!ready.value) return onWelcome ? null : '/welcome';
      if (unpaired.value) return at == '/unpaired' ? null : '/unpaired';
      if (at == '/unpaired') return '/';
      // Toddler lock pins the display to the Toybox (SPEC §9.3); a grown-up
      // exits from the Toybox corner.
      if (toddlerLock.value) return at == '/toybox' ? null : '/toybox';
      // Toybox only (SPEC §7.2): the Toybox and the settings its grown-up
      // corner opens; every other place leads back to the games.
      if (toybox.value) return at == '/toybox' || at == '/settings' || kToyboxOnlySettings.any((id) => at == '/settings/$id') ? null : '/toybox';
      // A paired kid-room/custom display only shows its Toybox; direct routes
      // to household data redirect. Settings stays reachable because the
      // screen itself requires a grown-up PIN (SEC-2/SEC-3).
      if (restricted.value) {
        const prefix = '/settings/';
        final session = ref.read(sessionProvider);
        // An admin display keeps Hub & devices reachable even when its own
        // role is restricted: the sole admin/Solo display must be able to
        // change its role back through the admin device route (SEC-15).
        final adminHub = session.isHub && session.admin;
        final section = at.startsWith(prefix) ? at.substring(prefix.length) : null;
        final allowed = at == '/toybox' || at == '/settings' || (section != null && (kRestrictedSettingsSections.contains(section) || (adminHub && section == 'hub')));
        if (allowed) return null;
        return at.startsWith('/settings') ? '/settings' : '/toybox';
      }
      if (onWelcome) return '/';
      return null;
    },
    routes: [
      GoRoute(path: '/welcome', builder: (_, _) => const OnboardingScreen()),
      GoRoute(path: '/recover', builder: (_, _) => const _StorageRecoveryScreen()),
      GoRoute(path: '/unpaired', builder: (_, _) => const UnpairedScreen()),
      GoRoute(path: '/pair/:code', builder: (_, state) => PairApprovalScreen(code: state.pathParameters['code']!)),
      StatefulShellRoute(
        builder: (context, state, shell) => shell,
        navigatorContainerBuilder: (context, shell, children) => AppShell(shell: shell, children: children),
        branches: [
          StatefulShellBranch(routes: [GoRoute(path: '/', builder: (_, _) => const HomeScreen())]),
          StatefulShellBranch(routes: [GoRoute(path: '/calendar', builder: (_, _) => const CalendarScreen())]),
          StatefulShellBranch(routes: [GoRoute(path: '/meals', builder: (_, _) => const MealsScreen())]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/lists',
              builder: (_, _) => const ListsScreen(),
              routes: [GoRoute(path: ':id', builder: (_, state) => ListsScreen(listId: state.pathParameters['id']))],
            ),
          ]),
          StatefulShellBranch(routes: [GoRoute(path: '/kids', builder: (_, _) => const KidsScreen())]),
          StatefulShellBranch(routes: [GoRoute(path: '/toybox', builder: (_, _) => const ToyboxScreen())]),
          StatefulShellBranch(routes: [GoRoute(path: '/weather', builder: (_, _) => const WeatherScreen())]),
          StatefulShellBranch(routes: [GoRoute(path: '/photos', builder: (_, _) => const PhotosScreen())]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: '/settings',
              builder: (_, _) => const SettingsScreen(),
              routes: [GoRoute(path: ':section', builder: (_, state) => SettingsScreen(section: state.pathParameters['section']))],
            ),
          ]),
        ],
      ),
    ],
  );
  ref.onDispose(() {
    router.dispose();
    ready.dispose();
    toybox.dispose();
    storageIssue.dispose();
    unpaired.dispose();
    toddlerLock.dispose();
    restricted.dispose();
  });
  return router;
});

/// A paired display whose secure token could not be read (transient keystore
/// error, locked Keychain, corrupt row). Never treat that as "first run":
/// retry without touching data, or explicitly erase local changes to re-pair
/// (SEC-9).
class _StorageRecoveryScreen extends ConsumerStatefulWidget {
  const _StorageRecoveryScreen();

  @override
  ConsumerState<_StorageRecoveryScreen> createState() => _StorageRecoveryScreenState();
}

class _StorageRecoveryScreenState extends ConsumerState<_StorageRecoveryScreen> {
  bool _busy = false;
  String? _eraseError;

  Future<void> _retry() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(sessionProvider.notifier).retryStoredSession();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _erase() async {
    if (_busy) return;
    final ok = await confirmDialog(
      context,
      title: 'Erase this device?',
      message: 'This deletes the local copy of the family’s data and any changes still waiting for the Hub on this device. '
          'Then you can pair it again. Only do this as a grown-up.',
      confirmLabel: 'Erase',
      danger: true,
      emoji: '🗝️',
    );
    if (ok != true || !mounted || _busy) return;
    setState(() {
      _busy = true;
      _eraseError = null;
    });
    try {
      await ref.read(sessionProvider.notifier).eraseAndUnpair();
    } on Object catch (e) {
      // Keep the recovery screen and the session when the Solo Hub data
      // could not be deleted, with a retry path (SEC-9).
      if (mounted) setState(() => _eraseError = 'Couldn’t erase this device: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return screenTid(
      'screen.recover',
      Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.all(t.space.xl),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: 640 * t.scale),
                child: DEmptyState(
                  id: 'recover',
                  emoji: '🔐',
                  title: 'Couldn’t unlock this device’s saved pairing',
                  message: 'The device’s secure storage didn’t answer, so its saved Hub pairing can’t be read right now. '
                      'Your local data and waiting changes are still here. Try again, or erase this device and pair again.',
                  action: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_eraseError != null) ...[
                        Padding(
                          padding: EdgeInsets.only(bottom: t.space.sm),
                          child: tid('recover.erase.error', Text(_eraseError!, style: t.text.caption.copyWith(color: t.colors.danger), textAlign: TextAlign.center)),
                        ),
                      ],
                      DButton(label: 'Try again', id: 'recover.retry', size: DButtonSize.lg, busy: _busy, onPressed: _busy ? null : _retry),
                      SizedBox(height: t.space.sm),
                      DButton(
                        label: 'Erase data and pair again',
                        id: 'recover.erase',
                        tone: DButtonTone.outline,
                        busy: _busy,
                        onPressed: _busy ? null : _erase,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Opened from the Hub's pairing QR code on an admin phone (SPEC §9.2).
class PairApprovalScreen extends ConsumerStatefulWidget {
  const PairApprovalScreen({super.key, required this.code});
  final String code;

  @override
  ConsumerState<PairApprovalScreen> createState() => _PairApprovalScreenState();
}

class _PairApprovalScreenState extends ConsumerState<PairApprovalScreen> {
  bool _busy = false;
  String? _result;

  Future<void> _approve() async {
    final api = ref.read(hubApiProvider);
    if (api == null) return;
    setState(() => _busy = true);
    try {
      await api.post('/api/admin/pair/approve', {'code': widget.code});
      if (mounted) setState(() => _result = 'Approved! The new display connects in a moment.');
    } on HubApiException catch (e) {
      if (mounted) setState(() => _result = e.friendly);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final admin = ref.watch(sessionProvider.select((s) => s.admin && s.isHub));
    return Scaffold(
      body: Center(
        child: Padding(
          padding: EdgeInsets.all(t.space.xl),
          child: DEmptyState(
            id: 'pair.approve',
            emoji: _result == null ? '📲' : '✅',
            title: _result ?? 'Approve display ${widget.code}?',
            message: admin ? null : 'Only an admin device can approve new displays.',
            action: _result != null
                ? DButton(label: 'Done', onPressed: () => context.go('/'))
                : DButton(label: 'Approve', id: 'pair.approve.ok', busy: _busy, onPressed: admin ? _approve : null),
          ),
        ),
      ),
    );
  }
}
