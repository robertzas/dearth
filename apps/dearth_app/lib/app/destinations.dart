import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/data/household.dart';
import '../core/providers.dart';

/// A top-level destination (SPEC §11.2). Roles can hide any of them.
class Destination {
  const Destination({
    required this.id,
    required this.label,
    required this.icon,
    required this.activeIcon,
    required this.path,
    this.phoneLabel,
  });

  final String id;
  final String label;
  final IconData icon;
  final IconData activeIcon;
  final String path;
  final String? phoneLabel;
}

/// Shell branches, in navigation order. Index = StatefulShellRoute branch.
const List<Destination> kDestinations = [
  Destination(id: 'home', label: 'Home', phoneLabel: 'Today', icon: Icons.home_outlined, activeIcon: Icons.home_rounded, path: '/'),
  Destination(id: 'calendar', label: 'Calendar', icon: Icons.calendar_month_outlined, activeIcon: Icons.calendar_month_rounded, path: '/calendar'),
  Destination(id: 'meals', label: 'Meals', icon: Icons.restaurant_menu_outlined, activeIcon: Icons.restaurant_menu_rounded, path: '/meals'),
  Destination(id: 'lists', label: 'Lists', icon: Icons.checklist_rounded, activeIcon: Icons.fact_check_rounded, path: '/lists'),
  Destination(id: 'kids', label: 'Kids', icon: Icons.child_care_outlined, activeIcon: Icons.child_care_rounded, path: '/kids'),
  Destination(id: 'toybox', label: 'Toys', icon: Icons.toys_outlined, activeIcon: Icons.toys_rounded, path: '/toybox'),
  Destination(id: 'weather', label: 'Weather', icon: Icons.wb_sunny_outlined, activeIcon: Icons.wb_sunny_rounded, path: '/weather'),
  Destination(id: 'photos', label: 'Photos', icon: Icons.photo_library_outlined, activeIcon: Icons.photo_library_rounded, path: '/photos'),
  Destination(id: 'settings', label: 'Settings', icon: Icons.settings_outlined, activeIcon: Icons.settings_rounded, path: '/settings'),
];

int destinationIndex(String id) => kDestinations.indexWhere((d) => d.id == id);


/// Whether [role] uses the restricted kid-room/custom profile (SEC-15):
/// only kid-visible tables and own-row display settings may be written.
bool isRestrictedRole(String role) => role == DeviceRole.kidRoom || role == DeviceRole.custom;

/// The role that governs this display's navigation, Settings and labels.
///
/// On a paired Hub/Solo display the role from the Welcome frame
/// ([Session.role]) is authoritative; a synced `devices` row can lag behind a
/// role change until the forced snapshot replaces it. A restricted role in
/// either place still fails closed, matching the local [Mutator] ACL so the
/// UI and writes never disagree. Local demo/Toybox sessions have no Hub role
/// and follow their local `devices` row (which the local role picker writes).
final effectiveRoleProvider = Provider<String>((ref) {
  final session = ref.watch(sessionProvider);
  // Read the raw devices row (not DeviceSettings.role/effectiveRole, which
  // depend on this provider): a lagging row must never hide a restriction.
  final rowRole = ref.watch(thisDeviceProvider.select((d) => d.value?.role)) ?? session.role;
  if (!session.isHub) return rowRole;
  if (isRestrictedRole(session.role)) return session.role;
  if (isRestrictedRole(rowRole)) return rowRole;
  return session.role;
});

/// Destinations a role gets until its dedicated layout lands (FR-DEV-02/03,
/// UX-16). Kid-room and custom devices only open the Toybox; kitchen, entry
/// and personal keep the full navigation.
bool destinationVisibleForRole(Destination d, String role) {
  if (isRestrictedRole(role)) return d.id == 'toybox';
  return true;
}
