import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/destinations.dart';
import '../../app/grown_up.dart';
import '../../core/data/household.dart';
import '../../core/data/household_data.dart';
import '../../core/data/same_rows.dart';
import '../../core/providers.dart';

/// The Kids screen's tab for the grown-ups' chores.
const String kGrownUpsTab = 'grown-ups';

class KidsTabController extends Notifier<String?> {
  @override
  String? build() {
    // Relocking grown-up mode forgets the protected tab: it must be opened
    // again with a PIN, never merely resumed (SPEC §9.3, UX-2).
    ref.listen(grownUpOpenProvider, (_, open) {
      if (!open && state == kGrownUpsTab) state = null;
    });
    return null;
  }

  void show(String tab) {
    if (tab == kGrownUpsTab && !ref.read(grownUpOpenProvider)) return;
    state = tab;
  }

  void clear() => state = null;
}

final _kidsTabChoiceProvider = NotifierProvider<KidsTabController, String?>(KidsTabController.new);

/// The selected tab: a kid's profile id, or [kGrownUpsTab]. Defaults to the
/// first kid. The Grown-ups tab is only selectable while the gate is open.
final kidsTabProvider = Provider<String>((ref) {
  final choice = ref.watch(_kidsTabChoiceProvider);
  final kids = ref.watch(kidsProvider);
  final grownUpOpen = ref.watch(grownUpOpenProvider);
  if (choice == kGrownUpsTab && grownUpOpen) return kGrownUpsTab;
  if (choice != null && choice != kGrownUpsTab && kids.any((k) => k.id == choice)) return choice;
  return kids.isEmpty ? kGrownUpsTab : kids.first.id;
});

void showKidsTab(WidgetRef ref, String tab) => ref.read(_kidsTabChoiceProvider.notifier).show(tab);

void clearKidsTab(WidgetRef ref) => ref.read(_kidsTabChoiceProvider.notifier).clear();

/// A kid's chores today: their own and the Anyone pool's kid chores
/// (SPEC FR-KID-01/02).
final kidChoresTodayProvider = Provider.family<List<ChoreToday>, String>((ref, kidId) => [
      for (final c in ref.watch(choresTodayProvider))
        if (!c.due.chore.adult && (c.due.profileId == kidId || c.due.profileId == null)) c,
    ]);

/// The grown-ups' household chores today (SPEC FR-KID-05).
final adultChoresTodayProvider = Provider<List<ChoreToday>>((ref) => [
      for (final c in ref.watch(choresTodayProvider))
        if (c.due.chore.adult) c,
    ]);

/// Completions waiting for a grown-up (SPEC FR-KID-03).
final waitingApprovalProvider = Provider<List<ChoreToday>>((ref) => [
      for (final c in ref.watch(choresTodayProvider))
        if (c.waitingApproval) c,
    ]);

// ──────────────────────────────── Routines ─────────────────────────────────

final routinesProvider = StreamProvider<List<Routine>>((ref) {
  final db = ref.watch(dbProvider);
  return (db.select(db.routines)
        ..where((r) => r.deleted.equals(false) & r.active.equals(true))
        ..orderBy([(r) => OrderingTerm.asc(r.sortKey), (r) => OrderingTerm.asc(r.title)]))
      .watch()
      .distinct((a, b) => sameSyncedRows(a, b, (r) => r.toJson()));
});

final _routineRunsProvider = StreamProvider.autoDispose.family<List<RoutineRun>, String>((ref, isoDate) {
  keepFor(ref);
  final db = ref.watch(dbProvider);
  return (db.select(db.routineRuns)..where((r) => r.date.equals(isoDate) & r.deleted.equals(false)))
      .watch()
      .distinct((a, b) => sameSyncedRows(a, b, (r) => r.toJson()));
});

/// A routine due today with its steps and today's run.
@immutable
class RoutineToday {
  const RoutineToday(this.routine, this.steps, this.run, this.date, this.profileId);
  final Routine routine;
  final List<RoutineStep> steps;
  final RoutineRun? run;
  final LocalDate date;
  final String? profileId;

  List<String> get doneSteps => decodeStringList(run?.doneSteps);
  bool get done => run?.status == 'done';
  int get progress => steps.where((s) => doneSteps.contains(s.id)).length;
}

final kidRoutinesTodayProvider = Provider.family<List<RoutineToday>, String>((ref, kidId) {
  final today = ref.watch(todayProvider);
  final routines = ref.watch(routinesProvider).value ?? const <Routine>[];
  final runs = {for (final r in ref.watch(_routineRunsProvider(today.iso)).value ?? const <RoutineRun>[]) r.id: r};
  return [
    for (final r in routines)
      if (isRoutineFor(r, kidId) && isDueOn(r.rrule, scheduleAnchor(r.anchorDate), today))
        RoutineToday(r, decodeSteps(r.steps), runs[routineRunId(r.id, today, kidId)], today, kidId),
  ];
});

/// A routine that names nobody is for every kid.
bool isRoutineFor(Routine r, String kidId) {
  final who = decodeStringList(r.profileIds);
  return who.isEmpty || who.contains(kidId);
}

// ───────────────────────────────── Boards ──────────────────────────────────

final _boardRowProvider = StreamProvider.family<Routine?, String>((ref, kidId) {
  final db = ref.watch(dbProvider);
  return (db.select(db.routines)..where((r) => r.id.equals(kidBoardId(kidId))))
      .watchSingleOrNull()
      .distinct((a, b) => sameSyncedRow(a, b, (r) => r.toJson()));
});

/// The First–Then or choice board up for a kid today (SPEC FR-KID-09/10).
final kidBoardProvider = Provider.family<KidBoard?, String>((ref, kidId) {
  final today = ref.watch(todayProvider);
  final runId = routineRunId(kidBoardId(kidId), today, kidId);
  final runs = ref.watch(_routineRunsProvider(today.iso)).value ?? const <RoutineRun>[];
  return KidBoard.of(ref.watch(_boardRowProvider(kidId)).value, runs.where((r) => r.id == runId).firstOrNull, today);
});

/// Whether this display may put boards up or away: the Hub takes no routines
/// from a kid's-room display (SPEC §8.5), only what she taps. Uses the
/// effective role so a stale devices row cannot allow boards after demotion.
final canMakeBoardsProvider = Provider<bool>((ref) => ref.watch(effectiveRoleProvider) != DeviceRole.kidRoom);

// ──────────────────────────────── Rewards ──────────────────────────────────

final rewardsProvider = StreamProvider<List<Reward>>((ref) {
  final db = ref.watch(dbProvider);
  return (db.select(db.rewards)
        ..where((r) => r.deleted.equals(false) & r.active.equals(true))
        ..orderBy([(r) => OrderingTerm.asc(r.cost), (r) => OrderingTerm.asc(r.title)]))
      .watch()
      .distinct((a, b) => sameSyncedRows(a, b, (r) => r.toJson()));
});

final redemptionsProvider = StreamProvider<List<Redemption>>((ref) {
  final db = ref.watch(dbProvider);
  return (db.select(db.redemptions)
        ..where((r) => r.deleted.equals(false))
        ..orderBy([(r) => OrderingTerm.desc(r.requestedMs)]))
      .watch()
      .distinct((a, b) => sameSyncedRows(a, b, (r) => r.toJson()));
});

final stickerPlacementsProvider = StreamProvider.family<List<StickerPlacement>, String>((ref, kidId) {
  final db = ref.watch(dbProvider);
  return (db.select(db.stickerPlacements)
        ..where((s) => s.profileId.equals(kidId) & s.deleted.equals(false))
        ..orderBy([(s) => OrderingTerm.asc(s.atMs)]))
      .watch()
      .distinct((a, b) => sameSyncedRows(a, b, (r) => r.toJson()));
});

/// Tokens that fill a reward jar (SPEC FR-KID-13).
final jarCapacityProvider = Provider<int>((ref) {
  final v = ref.watch(settingProvider('kids.jarSize')).value;
  return v is num && v >= 3 ? v.toInt() : 10;
});

/// The kid's sticker book theme (SPEC FR-KID-12).
final stickerThemeProvider = Provider.family<String, String>((ref, kidId) {
  final v = ref.watch(settingProvider('kids.stickerTheme.$kidId')).value;
  return v is String && kStickerThemes.containsKey(v) ? v : 'farm';
});

/// The pinned star goal (SPEC FR-KID-14): the chosen store reward, else the
/// cheapest one.
final kidGoalProvider = Provider.family<Reward?, String>((ref, kidId) {
  final store = [for (final r in ref.watch(rewardsProvider).value ?? const <Reward>[]) if (r.kind == 'store' && r.currency == Currency.star) r];
  final chosen = ref.watch(settingProvider('kids.goal.$kidId')).value;
  return store.where((r) => r.id == chosen).firstOrNull ?? store.firstOrNull;
});

/// The family team goal (SPEC FR-KID-15).
final familyGoalProvider = Provider<Reward?>((ref) => [
      for (final r in ref.watch(rewardsProvider).value ?? const <Reward>[])
        if (r.kind == 'family') r,
    ].firstOrNull);

/// The ledger rows about one completion or run, read once for an action
/// (handlers don't rely on providers staying live; AGENTS.md → Style).
Future<List<LedgerEntry>> ledgerFor(DearthDb db, String refTable, String refId) =>
    (db.select(db.ledgerEntries)..where((e) => e.refTable.equals(refTable) & e.refId.equals(refId) & e.deleted.equals(false))).get();

/// One person's live ledger rows, read once before an action (joining,
/// opening a jar) so the handler sees the real balance, not a paused provider.
Future<List<LedgerEntry>> ledgerForProfile(DearthDb db, String profileId) =>
    (db.select(db.ledgerEntries)..where((e) => e.profileId.equals(profileId) & e.deleted.equals(false))).get();

/// One person's live redemption requests, read once before asking a grown-up.
Future<List<Redemption>> redemptionsForProfile(DearthDb db, String profileId) =>
    (db.select(db.redemptions)..where((r) => r.profileId.equals(profileId) & r.deleted.equals(false))).get();

/// The profile id inside an actor string (`profile:<id>`), never its `#proof`.
String? actorProfileId(String? actor) => profileIdFromActor(actor);
