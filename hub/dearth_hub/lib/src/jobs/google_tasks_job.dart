import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:logging/logging.dart';

import '../integrations.dart';
import '../kernel.dart';
import '../storage.dart';
import 'scheduler.dart';

final _log = Logger('google-tasks');

/// Two-way list sync with Google Tasks (the owner's choice: Google Keep has
/// no API for personal accounts). Each chosen Dearth list mirrors the Google
/// task list of the same name, found or made on the first round. Tasks has
/// no push notifications, so remote changes are polled; an edit on any
/// display starts a round at once.
///
/// What the sync remembers per list lives in its job state: the task list,
/// when it last pulled, and each item's task with the time both last
/// matched (see [planTaskSync]).
class GoogleTasksJob implements HubJob, StoppableJob {
  GoogleTasksJob(this.integrations, this.jobs, {this.onTrigger}) {
    integrations.kernel.addListener(_onOps);
  }

  final Integrations integrations;
  final JobStore jobs;

  /// Asks the scheduler to run this job soon.
  final void Function()? onTrigger;

  /// Actions per round so a huge list syncs in durable slices (HUB-1).
  static const _maxActionsPerRound = 200;
  bool _more = false;
  bool _stopping = false;

  @override
  void requestStop() => _stopping = true;

  HubKernel get kernel => integrations.kernel;

  @override
  String get id => 'google-tasks';

  @override
  Duration nextDelay() => _more ? const Duration(seconds: 5) : const Duration(minutes: 3);

  void _onOps(List<SeqOp> ops, DeviceIdentity origin) {
    if (origin.deviceId == DeviceIdentity.hub.deviceId) return;
    if (ops.any((o) => o.op.table == 'list_items' || (o.op.table == 'settings' && o.op.rowId.endsWith(SettingKeys.listsGoogleTasks)))) onTrigger?.call();
  }

  @override
  Future<void> run() async {
    _more = false;
    if (_stopping) return;
    final setting = await integrations.setting(SettingKeys.listsGoogleTasks);
    if (_stopping) return;
    final listIds = [for (final l in setting['lists'] is List ? setting['lists']! as List : const []) '$l'];
    if (listIds.isEmpty) return;
    final account = await tasksAccount(setting['account'] as String?);
    if (_stopping) return;
    if (account == null) {
      await integrations.report('google-tasks', ok: false, message: 'Allow Google Tasks: sign in to Google again from Settings → Lists');
      return;
    }
    final api = GoogleTasksApi(integrations.fetcher, () => integrations.googleAccessToken(account));
    var ok = true;
    String? problem;
    var more = false;
    for (final listId in listIds) {
      if (_stopping) break;
      try {
        if (await _syncList(api, listId)) more = true;
      } on ProviderException catch (e) {
        ok = false;
        problem = e.isAuth ? 'Reconnect Google ($account)' : (e.isForbidden ? 'Google refused: ${e.message}' : e.message);
        _log.warning('Google Tasks sync of $listId failed: $e');
      } on Object catch (e, st) {
        // A malformed task or unexpected error in one list must not abort the
        // remaining sources or hide the failure (HUB-10).
        ok = false;
        problem = 'Google Tasks sync failed: $e';
        _log.warning('Google Tasks sync of $listId failed', e, st);
      }
    }
    _more = more;
    if (_stopping) return;
    await integrations.report('google-tasks', ok: ok, message: problem ?? 'Synced ${listIds.length} ${listIds.length == 1 ? 'list' : 'lists'} with Google Tasks ($account)');
  }

  /// The Google account to sync with: the chosen one, else the first that
  /// allowed Google Tasks.
  Future<String?> tasksAccount(String? chosen) async {
    for (final id in await integrations.googleAccounts()) {
      if (chosen != null && chosen.isNotEmpty && id != chosen) continue;
      final stored = await integrations.vault.getJson('${SecretIds.googleAccountPrefix}$id');
      final tokens = stored?['tokens'];
      final scope = tokens is Map ? tokens['scope'] as String? ?? '' : '';
      if (scope.contains(GoogleTasksApi.scope)) return id;
    }
    return null;
  }

  static int _changedMs(String? clock) {
    final clocks = decodeClock(clock).values.map(Hlc.tryParse).whereType<Hlc>();
    return clocks.isEmpty ? 0 : clocks.map((h) => h.millis).reduce(math.max);
  }

  Future<bool> _syncList(GoogleTasksApi api, String listId) async {
    if (_stopping) return false;
    final db = kernel.db;
    final list = await (db.select(db.lists)..where((t) => t.id.equals(listId))).getSingleOrNull();
    if (_stopping) return false;
    if (list == null || list.deleted) return false;
    final stateId = 'gtasks:$listId';
    final state = await jobs.data(stateId);
    var taskList = state['taskList'] as String?;
    if (taskList == null) {
      final name = list.title.trim().toLowerCase();
      final existing = (await api.taskLists()).where((l) => l.title.trim().toLowerCase() == name).firstOrNull;
      taskList = (existing ?? await api.insertTaskList(list.title)).id;
    }
    final links = <String, TaskLink>{
      if (state['links'] is Map)
        for (final e in (state['links']! as Map).entries)
          if (e.value is List && (e.value as List).length == 2) '${e.key}': TaskLink('${(e.value as List)[0]}', ((e.value as List)[1] as num).toInt()),
    };
    final pulled = (state['pulledMs'] as num?)?.toInt();
    final fullMs = (state['fullMs'] as num?)?.toInt() ?? 0;
    final nowMs = integrations.fetcher.nowMs(GoogleTasksApi.provider);
    // Reconcile the whole list once a day, and when there is no watermark:
    // this recovers from a clock skew or missed window (HUB-10).
    final full = pulled == null || nowMs - fullMs > const Duration(hours: 24).inMilliseconds;
    // A minute of overlap: a task updated during the last round isn't missed.
    final remote = await api.tasks(taskList, updatedMinMs: full ? null : pulled - 60000);
    if (_stopping) return false;
    var highWater = pulled ?? 0;
    for (final t in remote) {
      if (t.updatedMs > highWater) highWater = t.updatedMs;
    }
    if (highWater == 0) highWater = nowMs;
    Map<String, Object?> snapshot({int? pulledMs, int? fullAt}) => {
          'taskList': taskList,
          'pulledMs': pulledMs ?? pulled,
          'fullMs': fullAt ?? fullMs,
          'links': {for (final e in links.entries) e.key: [e.value.taskId, e.value.syncedMs]},
        };
    // Persist the resolved task list before mutating anything: a crash must
    // not create a second Google list next round.
    await jobs.write(stateId, data: snapshot());
    if (_stopping) return false;
    final rows = await (db.select(db.listItems)..where((t) => t.listId.equals(listId))).get();
    final items = [
      for (final r in rows) TaskSyncItem(id: r.id, text: r.itemText, note: r.note, checked: r.checked, deleted: r.deleted, changedMs: _changedMs(r.syncClock)),
    ];
    var lastKey = rows.where((r) => !r.deleted).map((r) => r.sortKey).fold<String?>(null, (a, b) => a == null || b.compareTo(a) > 0 ? b : a);
    final touched = <String>{};
    final writes = <Op>[];
    final actions = planTaskSync(items: items, remote: remote, links: links);
    Future<void> flushLocal() async {
      if (writes.isEmpty) return;
      await kernel.write(writes);
      writes.clear();
      if (touched.isEmpty) return;
      // The sync's own writes aren't news next round: each link remembers the
      // clock its write left on the item.
      final fresh = await (db.select(db.listItems)..where((t) => t.id.isIn(touched))).get();
      for (final r in fresh) {
        final l = links[r.id];
        if (l != null) links[r.id] = TaskLink(l.taskId, math.max(l.syncedMs, _changedMs(r.syncClock)));
      }
      touched.clear();
    }

    var applied = 0;
    final batch = actions.take(_maxActionsPerRound).toList();
    for (final action in batch) {
      if (_stopping) break;
      lastKey = await _apply(action, api, taskList, list, links, touched, writes, lastKey);
      applied++;
      // Flush local writes before saving the link, and save the link before
      // the next remote call: a 500/timeout can neither lose a synced row
      // nor re-insert/re-patch a remote task on the next round (HUB-1).
      await flushLocal();
      await jobs.write(stateId, data: snapshot());
    }
    await flushLocal();
    // Advance pulledMs only when every planned action was applied. A capped
    // round keeps the old watermark so the next round fetches the same remote
    // changes again and links/rows already applied suppress duplicates (HUB-1);
    // advancing it early left unprocessed remote tasks lost or re-inserted.
    final complete = applied == actions.length;
    await jobs.write(stateId, data: snapshot(pulledMs: complete ? highWater : pulled, fullAt: complete && full ? nowMs : fullMs));
    return !complete;
  }

  /// Applies one planned write (remote now, local ones into [writes]);
  /// returns the list's last sort key.
  Future<String?> _apply(TaskSyncAction a, GoogleTasksApi api, String taskList, DList list, Map<String, TaskLink> links, Set<String> touched, List<Op> writes, String? lastKey) async {
    final now = integrations.fetcher.nowMs(GoogleTasksApi.provider);
    Map<String, Object?> fieldsOf(GoogleTask t) => {
          'text': t.title,
          'note': (t.notes ?? '').isEmpty ? null : t.notes,
          'checked': t.completed,
          'checked_ms': t.completed ? (t.updatedMs == 0 ? now : t.updatedMs) : null,
          'deleted': false,
        };
    switch (a) {
      case InsertTask(:final item):
        final t = await api.insertTask(taskList, title: item.text, notes: item.note, completed: item.checked);
        links[item.id] = TaskLink(t.id, [t.updatedMs, now, item.changedMs].reduce(math.max));
      case PatchTask(:final item, :final taskId):
        final t = await api.patchTask(taskList, taskId, title: item.text, notes: item.note, completed: item.checked);
        links[item.id] = TaskLink(taskId, [t.updatedMs, now, item.changedMs].reduce(math.max));
      case DeleteTask(:final itemId, :final taskId):
        await api.deleteTask(taskList, taskId);
        links.remove(itemId);
      case InsertItem(:final task):
        final itemId = stableId('gtask', [list.id, task.id]);
        lastKey = sortKeyAfter(lastKey);
        writes.add(kernel.mutator.makeOp('list_items', itemId, {
          'list_id': list.id,
          ...fieldsOf(task),
          // Shopping lists group by aisle, as if typed on a display.
          'category': list.kind == 'shopping' ? parseIngredientLine(task.title).aisle.name : null,
          'sort_key': lastKey,
        }));
        links[itemId] = TaskLink(task.id, math.max(now, task.updatedMs));
        touched.add(itemId);
      case UpdateItem(:final itemId, :final task):
        writes.add(kernel.mutator.makeOp('list_items', itemId, fieldsOf(task)));
        links[itemId] = TaskLink(task.id, math.max(now, task.updatedMs));
        touched.add(itemId);
      case DeleteItem(:final itemId):
        writes.add(kernel.mutator.makeOp('list_items', itemId, const {}, kind: OpKind.delete));
        links.remove(itemId);
      case LinkPair(:final itemId, :final task, :final then):
        links[itemId] = TaskLink(task.id, math.max(now, task.updatedMs));
        if (then != null) lastKey = await _apply(then, api, taskList, list, links, touched, writes, lastKey);
      case Forget(:final itemId):
        links.remove(itemId);
    }
    return lastKey;
  }
}
