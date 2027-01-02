import 'package:dearth_core/dearth_core.dart';

import '../../core/data/household_data.dart' show ChoreToday;
import '../calendar/event_ops.dart' show MakeOp;

/// Kids' chores, rewards and routines as ops (SPEC §10.7). The ledger is
/// append-only (AGENTS.md rule 4): grants are insert-only rows with stable
/// ids, and an undo appends compensating entries instead of deleting.

const String _choreRef = 'chore_instances';
const String _routineRef = 'routine_runs';

/// What one completion earns (SPEC FR-KID-01/13/14/15): the chore's stars,
/// jar tokens and a sticker for the kid who did it, and a drop in the family
/// jar for every completion, adults' included.
List<(String? profileId, String currency, int delta)> choreRewards(Chore chore, {required String? doer}) => [
      if (!chore.adult && doer != null) ...[
        if (chore.stars > 0) (doer, Currency.star, chore.stars),
        if (chore.jar > 0) (doer, Currency.jar, chore.jar),
        if (chore.sticker) (doer, Currency.sticker, 1),
      ],
      (null, Currency.family, 1),
    ];

/// Active ledger entries for [refTable]/[refId]. Zero-delta rows are legacy
/// poison that the Hub excludes from grant revisions and undo cycles, so
/// counting them here would mint ids the Hub rejects forever.
Iterable<LedgerEntry> _refs(List<LedgerEntry> ledger, String refTable, String refId) =>
    ledger.where((e) => !e.deleted && e.delta != 0 && e.refTable == refTable && e.refId == refId);

/// Grants for [refTable]/[refId] that aren't already on the ledger. Ids count
/// earlier entries per currency, so two devices granting the same completion
/// offline produce the same row (insert-only: first writer wins), and a
/// re-completion after an undo gets a fresh one.
List<Op> _grants(
  MakeOp op,
  List<(String?, String, int)> rewards, {
  required String refTable,
  required String refId,
  required List<LedgerEntry> ledger,
  required String reason,
  required String? by,
  required int nowMs,
  String? note,
}) {
  final mine = _refs(ledger, refTable, refId).toList();
  return [
    for (final (pid, currency, delta) in rewards)
      if (mine.where((e) => e.currency == currency).fold<int>(0, (a, e) => a + e.delta) <= 0)
        op(
          'ledger_entries',
          grantLedgerId(refTable, refId, currency, mine.where((e) => e.currency == currency).length),
          {
            'profile_id': pid,
            'currency': currency,
            'delta': delta,
            'reason': reason,
            'ref_table': refTable,
            'ref_id': refId,
            'at_ms': nowMs,
            'by_profile_id': by,
            'note': note,
          },
          kind: OpKind.insertOnly,
        ),
  ];
}

/// The person a completion counts for: the assignee, or whoever did an
/// Anyone-pool chore.
String? doerOf(ChoreToday c, String? actor) => c.due.profileId ?? actor;

/// "I did it!" (SPEC FR-KID-03). Rewards are granted now, or on approval
/// when the chore needs a grown-up's OK.
List<Op> completeChoreOps(MakeOp op, ChoreToday c, {required List<LedgerEntry> ledger, String? actor, required int nowMs}) {
  final d = c.due;
  final chore = d.chore;
  final doer = doerOf(c, actor);
  return [
    op(_choreRef, d.instanceId, choreInstanceCompletionFields(
      choreId: chore.id,
      date: d.date.iso,
      profileId: d.profileId,
      completedBy: doer,
      completedMs: nowMs,
      // Freeze what this completion earns: later edits or deactivation of the
      // chore must not erase stars already earned (FR-KID-03/SEC-1).
      rewardStars: chore.adult ? 0 : chore.stars,
      rewardJar: chore.adult ? 0 : chore.jar,
      rewardSticker: !chore.adult && chore.sticker,
      rewardNeedsApproval: chore.needsApproval,
    )),
    if (!chore.needsApproval)
      ..._grants(op, choreRewards(chore, doer: doer), refTable: _choreRef, refId: d.instanceId, ledger: ledger, reason: LedgerReason.chore, by: doer, nowMs: nowMs, note: chore.title),
  ];
}

/// A grown-up approves a waiting completion (SPEC FR-KID-03).
List<Op> approveChoreOps(MakeOp op, ChoreToday c, {required List<LedgerEntry> ledger, required String? approver, required int nowMs}) {
  final d = c.due;
  final doer = c.instance?.completedBy ?? d.profileId;
  final inst = c.instance;
  final frozen = inst != null && (inst.rewardStars != null || inst.rewardJar != null || inst.rewardSticker != null);
  final rewards = frozen
      ? [
          if (doer != null && (inst.rewardStars ?? 0) > 0) (doer, Currency.star, inst.rewardStars!),
          if (doer != null && (inst.rewardJar ?? 0) > 0) (doer, Currency.jar, inst.rewardJar!),
          if (doer != null && inst.rewardSticker == true) (doer, Currency.sticker, 1),
          (null, Currency.family, 1),
        ]
      : choreRewards(d.chore, doer: doer);
  return [
    op(_choreRef, d.instanceId, {'status': ChoreStatus.approved, 'approved_by': approver}),
    ..._grants(op, rewards, refTable: _choreRef, refId: d.instanceId, ledger: ledger, reason: LedgerReason.chore, by: approver, nowMs: nowMs, note: d.chore.title),
  ];
}

/// Undo (SPEC FR-KID-03, within 30 s): back to pending, and whatever the
/// completion granted is balanced by compensating entries. A grown-up sending
/// a waiting completion back uses it too (nothing was granted yet).
List<Op> undoChoreOps(MakeOp op, ChoreToday c, {required List<LedgerEntry> ledger, required int nowMs}) {
  final id = c.due.instanceId;
  final mine = _refs(ledger, _choreRef, id).toList();
  final net = <(String?, String), int>{};
  for (final e in mine) {
    net[(e.profileId, e.currency)] = (net[(e.profileId, e.currency)] ?? 0) + e.delta;
  }
  final count = <String, int>{};
  for (final e in mine) {
    count[e.currency] = (count[e.currency] ?? 0) + 1;
  }
  return [
    op(_choreRef, id, choreInstanceUndoFields()),
    for (final MapEntry(key: (pid, currency), value: delta) in net.entries)
      if (delta > 0)
        op(
          'ledger_entries',
          grantLedgerId(_choreRef, id, currency, count[currency]!),
          {'profile_id': pid, 'currency': currency, 'delta': -delta, 'reason': LedgerReason.undo, 'ref_table': _choreRef, 'ref_id': id, 'at_ms': nowMs},
          kind: OpKind.insertOnly,
        ),
  ];
}

/// Stickers still to place: earned minus placed. Placing never takes
/// anything away (SPEC FR-KID-21: no loss mechanics).
int stickersToPlace(Map<String, int> balance, int placed) => ((balance[Currency.sticker] ?? 0) - placed).clamp(0, 1 << 30);

/// Puts a chosen sticker on the book's scene (SPEC FR-KID-12). Positions are
/// fractions of the scene so every screen size shows the same page.
List<Op> placeStickerOps(MakeOp op, {required String profileId, required String sticker, required double x, required double y, int page = 0, double scale = 1, double rotation = 0, required int nowMs, String? id}) => [
      op('sticker_placements', id ?? newId(), {
        'profile_id': profileId,
        'page': page,
        'sticker': sticker,
        'x': x.clamp(0.0, 1.0),
        'y': y.clamp(0.0, 1.0),
        'scale': scale,
        'rotation': rotation,
        'at_ms': nowMs,
      }),
    ];

/// Opens a full reward jar (SPEC FR-KID-13): the tokens become the revealed
/// surprise, recorded on the ledger with what it was. The entry id counts
/// earlier jar reveals for this kid, so two offline devices opening the same
/// full jar converge on one deduction (insert-only: first writer wins); a
/// re-read balance below [capacity] yields no op.
List<Op> openJarOps(
  MakeOp op, {
  required String profileId,
  required int capacity,
  required Reward reward,
  required int nowMs,
  List<LedgerEntry>? ledger,
  String? id,
}) {
  if (ledger != null && (balances(ledger, profileId)[Currency.jar] ?? 0) < capacity) return const [];
  final reveals = ledger?.where((e) => !e.deleted && e.profileId == profileId && e.reason == LedgerReason.jarReveal).length ?? 0;
  return [
    op(
      'ledger_entries',
      id ?? stableId('jar_reveal', [profileId, reveals]),
      {'profile_id': profileId, 'currency': Currency.jar, 'delta': -capacity, 'reason': LedgerReason.jarReveal, 'ref_table': 'rewards', 'ref_id': reward.id, 'at_ms': nowMs, 'note': reward.title},
      kind: OpKind.insertOnly,
    ),
  ];
}

/// A kid asks for a store reward (SPEC FR-KID-14); a grown-up decides. The
/// request id counts earlier requests for this kid and reward, so double taps
/// or concurrent offline asks converge on one pending row instead of stacking
/// duplicates; asking again while one is pending yields no op.
List<Op> requestRewardOps(
  MakeOp op, {
  required Reward reward,
  required String profileId,
  required int nowMs,
  List<Redemption>? redemptions,
  String? id,
}) {
  if (redemptions != null &&
      redemptions.any((r) => !r.deleted && r.profileId == profileId && r.rewardId == reward.id && r.status == RedemptionStatus.pending)) {
    return const [];
  }
  final prior = redemptions?.where((r) => !r.deleted && r.profileId == profileId && r.rewardId == reward.id).length ?? 0;
  return [
    op('redemptions', id ?? stableId('redemption', [profileId, reward.id, prior]),
        {'reward_id': reward.id, 'profile_id': profileId, 'cost': reward.cost, 'status': RedemptionStatus.pending, 'requested_ms': nowMs}),
  ];
}

/// Approving spends the stars; declining spends nothing.
List<Op> decideRedemptionOps(MakeOp op, Redemption r, {required bool approve, required String? by, required String currency, required int nowMs}) => [
      op('redemptions', r.id, {'status': approve ? RedemptionStatus.approved : RedemptionStatus.declined, 'decided_by': by, 'decided_ms': nowMs}),
      if (approve && r.cost > 0)
        op(
          'ledger_entries',
          stableId('redeem', [r.id]),
          {'profile_id': r.profileId, 'currency': currency, 'delta': -r.cost, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': r.id, 'at_ms': nowMs, 'by_profile_id': by},
          kind: OpKind.insertOnly,
        ),
    ];

/// Records routine progress (SPEC FR-KID-07). Finishing earns a star and a
/// family drop, once per run.
List<Op> routineProgressOps(
  MakeOp op, {
  required Routine routine,
  required LocalDate date,
  required String? profileId,
  required List<String> doneSteps,
  required int totalSteps,
  RoutineRun? existing,
  required List<LedgerEntry> ledger,
  required int nowMs,
}) {
  final id = routineRunId(routine.id, date, profileId);
  final complete = totalSteps > 0 && doneSteps.length >= totalSteps;
  return [
    op(_routineRef, id, {
      'routine_id': routine.id,
      'date': date.iso,
      'profile_id': profileId,
      'done_steps': doneSteps,
      'status': complete ? 'done' : 'running',
      'started_ms': existing?.startedMs ?? nowMs,
      'completed_ms': complete ? nowMs : null,
      'deleted': false,
    }),
    if (complete)
      ..._grants(
        op,
        [if (profileId != null) (profileId, Currency.star, 1), (null, Currency.family, 1)],
        refTable: _routineRef,
        refId: id,
        ledger: ledger,
        reason: LedgerReason.routine,
        by: profileId,
        nowMs: nowMs,
        note: routine.title,
      ),
  ];
}

/// Puts a board up for a kid (SPEC FR-KID-09/10), over the one before it.
/// `active` stays false: a board is never a routine that comes due. Every
/// item needs a fresh id, so an earlier board's taps don't count.
List<Op> showBoardOps(MakeOp op, {required String kidId, required BoardKind kind, required String title, required List<RoutineStep> items, required LocalDate date}) => [
      op('routines', kidBoardId(kidId), {
        'title': title.trim(),
        'emoji': null,
        'kind': kind.id,
        'profile_ids': [kidId],
        'steps': [for (final s in items) s.toJson()],
        'anchor_date': date.iso,
        'active': false,
        'deleted': false,
      }),
    ];

/// What she tapped on her board: its run for the day. Boards earn nothing, so
/// "then" stays the reward (SPEC FR-KID-09).
List<Op> tapBoardOps(MakeOp op, {required String kidId, required List<String> tapped, required int total, required LocalDate date, required int nowMs}) {
  final id = kidBoardId(kidId);
  final done = tapped.length >= total;
  return [
    op(_routineRef, routineRunId(id, date, kidId), {
      'routine_id': id,
      'date': date.iso,
      'profile_id': kidId,
      'done_steps': tapped,
      'status': done ? 'done' : 'running',
      'completed_ms': done ? nowMs : null,
      'deleted': false,
    }),
  ];
}
