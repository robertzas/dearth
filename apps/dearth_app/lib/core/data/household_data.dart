import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import 'calendar.dart';
import 'household.dart';
import 'same_rows.dart';

// ──────────────────────────────── Lists ─────────────────────────────────────

final listsProvider = StreamProvider<List<DList>>((ref) {
  final db = ref.watch(dbProvider);
  return (db.select(db.lists)
        ..where((l) => l.deleted.equals(false) & l.isTemplate.equals(false))
        ..orderBy([(l) => OrderingTerm.asc(l.sortKey), (l) => OrderingTerm.asc(l.title)]))
      .watch()
      .distinct((a, b) => sameSyncedRows(a, b, (r) => r.toJson()));
});

final listItemsProvider = StreamProvider.family<List<ListItem>, String>((ref, listId) {
  final db = ref.watch(dbProvider);
  return (db.select(db.listItems)
        ..where((i) => i.listId.equals(listId) & i.deleted.equals(false))
        ..orderBy([(i) => OrderingTerm.asc(i.checked), (i) => OrderingTerm.asc(i.sortKey)]))
      .watch()
      .distinct((a, b) => sameSyncedRows(a, b, (r) => r.toJson()));
});

/// Unchecked item counts per list (badges, Home preview).
final openItemCountsProvider = StreamProvider<Map<String, int>>((ref) {
  final db = ref.watch(dbProvider);
  final count = db.listItems.id.count();
  final q = db.selectOnly(db.listItems)
    ..addColumns([db.listItems.listId, count])
    ..where(db.listItems.deleted.equals(false) & db.listItems.checked.equals(false))
    ..groupBy([db.listItems.listId]);
  return q.watch().map((rows) => {for (final r in rows) r.read(db.listItems.listId)!: r.read(count) ?? 0}).distinct(mapEquals);
});

// ──────────────────────────────── Notes ─────────────────────────────────────

/// Notes and announcements that are live now (FR-NOTE-01).
class ActiveNotes extends Notifier<List<Note>> {
  List<Note>? _last;

  @override
  List<Note> build() {
    final notes = ref.watch(_notesProvider).value ?? const <Note>[];
    final now = ref.watch(nowMinuteMsProvider);
    final out = <Note>[
      for (final n in notes)
        if ((n.startsMs == null || n.startsMs! <= now) && (n.expiresMs == null || n.expiresMs! > now)) n,
    ];
    // A minute tick with the same visible notes must not rebuild Home (PERF-7).
    final last = _last;
    if (last != null && listEquals(last, out)) {
      _last = last;
      return last;
    }
    return _last = List.unmodifiable(out);
  }
}

final activeNotesProvider = NotifierProvider<ActiveNotes, List<Note>>(ActiveNotes.new);

final _notesProvider = StreamProvider<List<Note>>((ref) {
  final db = ref.watch(dbProvider);
  return (db.select(db.notes)
        ..where((n) => n.deleted.equals(false))
        ..orderBy([(n) => OrderingTerm.desc(n.pinned), (n) => OrderingTerm.asc(n.sortKey), (n) => OrderingTerm.desc(n.id)]))
      .watch()
      .distinct((a, b) => sameSyncedRows(a, b, (r) => r.toJson()));
});

// ──────────────────────────────── Meals ─────────────────────────────────────

@immutable
class PlannedMeal {
  const PlannedMeal(this.entry, this.recipe);
  final MealEntry entry;
  final Recipe? recipe;
  String get title => recipe?.title ?? entry.title ?? 'Meal';
}

final mealSlotsProvider = Provider<List<(String id, String label, String emoji)>>((ref) {
  final v = ref.watch(settingProvider(SettingKeys.mealSlots)).value;
  final slots = <(String, String, String)>[
    if (v is List)
      for (final s in v)
        if (s is Map) ('${s['id']}', '${s['label'] ?? s['id']}', '${s['emoji'] ?? '🍽️'}'),
  ];
  return slots.isEmpty ? const [('breakfast', 'Breakfast', '🥣'), ('lunch', 'Lunch', '🥪'), ('dinner', 'Dinner', '🍽️')] : slots;
});

final mealsInRangeProvider = StreamProvider.autoDispose.family<List<PlannedMeal>, DayRange>((ref, range) {
  keepFor(ref);
  final db = ref.watch(dbProvider);
  final q = db.select(db.mealEntries).join([leftOuterJoin(db.recipes, db.recipes.id.equalsExp(db.mealEntries.recipeId))])
    ..where(db.mealEntries.deleted.equals(false) &
        db.mealEntries.date.isBiggerOrEqualValue(range.start.iso) &
        db.mealEntries.date.isSmallerThanValue(range.end.iso))
    ..orderBy([OrderingTerm.asc(db.mealEntries.date), OrderingTerm.asc(db.mealEntries.sortKey)]);
  return q.watch().map((rows) => [
        for (final r in rows) PlannedMeal(r.readTable(db.mealEntries), r.readTableOrNull(db.recipes)),
      ]).distinct(_sameMeals);
});

bool _sameMeals(List<PlannedMeal> a, List<PlannedMeal> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!sameSyncedRow(a[i].entry, b[i].entry, (r) => r.toJson())) return false;
    if (!sameSyncedRow(a[i].recipe, b[i].recipe, (r) => r.toJson())) return false;
  }
  return true;
}

/// Tonight's dinner and tomorrow's (FR-MEAL-05).
final dinnerPreviewProvider = Provider<(PlannedMeal?, PlannedMeal?)>((ref) {
  final today = ref.watch(todayProvider);
  final meals = ref.watch(mealsInRangeProvider(DayRange(today, 2))).value ?? const <PlannedMeal>[];
  PlannedMeal? pick(LocalDate d) {
    final day = meals.where((m) => m.entry.date == d.iso).toList();
    return day.where((m) => m.entry.slot == 'dinner').firstOrNull ?? day.lastOrNull;
  }

  return (pick(today), pick(today.addDays(1)));
});

// ──────────────────────────────── Kids ──────────────────────────────────────

final choresProvider = StreamProvider<List<Chore>>((ref) {
  final db = ref.watch(dbProvider);
  return (db.select(db.chores)
        ..where((c) => c.deleted.equals(false))
        ..orderBy([(c) => OrderingTerm.asc(c.sortKey), (c) => OrderingTerm.asc(c.title)]))
      .watch()
      .distinct((a, b) => sameSyncedRows(a, b, (r) => r.toJson()));
});

final _choreInstancesProvider = StreamProvider.autoDispose.family<List<ChoreInstance>, String>((ref, isoDate) {
  keepFor(ref);
  final db = ref.watch(dbProvider);
  return (db.select(db.choreInstances)..where((c) => c.date.equals(isoDate) & c.deleted.equals(false)))
      .watch()
      .distinct((a, b) => sameSyncedRows(a, b, (r) => r.toJson()));
});

/// A due chore with its completion state for one day.
@immutable
class ChoreToday {
  const ChoreToday(this.due, this.instance);
  final DueChore due;
  final ChoreInstance? instance;
  String get status => instance?.status ?? ChoreStatus.pending;
  bool get done => ChoreStatus.isComplete(status);
  bool get waitingApproval => status == ChoreStatus.done && due.chore.needsApproval;
}

final choresForDayProvider = Provider.autoDispose.family<List<ChoreToday>, LocalDate>((ref, day) {
  keepFor(ref);
  final chores = ref.watch(choresProvider).value ?? const <Chore>[];
  final instances = {for (final i in ref.watch(_choreInstancesProvider(day.iso)).value ?? const <ChoreInstance>[]) i.id: i};
  return [for (final d in dueChores(chores, day)) ChoreToday(d, instances[d.instanceId])];
});

final choresTodayProvider = Provider<List<ChoreToday>>((ref) => ref.watch(choresForDayProvider(ref.watch(todayProvider))));

/// Ledger totals by profile (null = family pool), then currency. Summed in
/// SQL: the ledger is append-only and only grows, and holding every grant
/// ever made in memory to re-add it in Dart on each new row doesn't scale.
final _ledgerTotalsProvider = StreamProvider<Map<String?, Map<String, int>>>((ref) {
  final db = ref.watch(dbProvider);
  return db
      .customSelect(
        'SELECT profile_id, currency, SUM(delta) AS total FROM ledger_entries WHERE deleted = 0 GROUP BY profile_id, currency',
        readsFrom: {db.ledgerEntries},
      )
      .watch()
      .map((rows) {
        final out = <String?, Map<String, int>>{};
        for (final r in rows) {
          (out[r.readNullable<String>('profile_id')] ??= {})[r.read<String>('currency')] = r.read<int>('total');
        }
        return out;
      })
      .distinct(sameNestedMap);
});

/// Balances per currency for a profile (null = family pool).
final balancesProvider = Provider.family<Map<String, int>, String?>((ref, profileId) {
  return ref.watch(_ledgerTotalsProvider.select((v) => v.value?[profileId])) ?? const <String, int>{};
});
