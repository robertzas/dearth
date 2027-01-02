import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart';
import 'package:logging/logging.dart';

import '../kernel.dart';
import '../storage.dart';

final _log = Logger('google-outbox');

/// An event whose wall edits Google doesn't have yet.
class WaitingEdit {
  WaitingEdit({this.reminders = false, this.repeat = false, this.deleted = false, this.tries = 0});

  factory WaitingEdit.fromJson(Map<String, Object?> j) =>
      WaitingEdit(reminders: j['reminders'] == true, repeat: j['repeat'] == true, deleted: j['deleted'] == true, tries: j.integer('tries') ?? 0);

  /// A device changed its reminders: only then are they sent, so a title
  /// edit on the wall leaves a parent's own phone reminders alone.
  bool reminders;

  /// A device wrote its repeat, which every save in the editor does. When it
  /// has none, Google may still have one to take away.
  bool repeat;

  /// A device deleted it. A row the Hub tombstoned itself (gone from the
  /// feed) must not be deleted in Google.
  bool deleted;
  int tries;

  Map<String, Object?> toJson() => {if (reminders) 'reminders': true, if (repeat) 'repeat': true, if (deleted) 'deleted': true, if (tries > 0) 'tries': tries};
}

/// The wall edits on their way to Google (SPEC §13.2), in `job_states`.
///
/// They are read from the op log after a cursor. The log gets an edit in the
/// transaction that applies it, so a Hub that stops at any moment finds it
/// again: until [save], the old cursor still points before it.
class GoogleOutbox {
  GoogleOutbox(this.kernel, this.jobs);

  final HubKernel kernel;
  final JobStore jobs;

  static const stateId = 'google-calendar:outbox';

  /// By event id.
  final Map<String, WaitingEdit> waiting = {};

  /// Edits Google refused, by event id: `{title, calendar, source, reason}`.
  /// Kept for Settings → Calendars until the event is edited again.
  final Map<String, Map<String, Object?>> refused = {};
  int _cursor = 0;
  bool _loaded = false, _changed = false;

  bool get isEmpty => waiting.isEmpty && refused.isEmpty;

  /// Takes in the edits made since the last look. Without a cursor that is
  /// the whole log (30 days).
  Future<void> collect() async {
    if (!_loaded) {
      final saved = await jobs.data(stateId);
      _cursor = saved.integer('cursor') ?? 0;
      for (final MapEntry(:key, :value) in saved.obj('waiting').entries) {
        if (value is Map<String, Object?>) waiting[key] = WaitingEdit.fromJson(value);
      }
      for (final MapEntry(:key, :value) in saved.obj('refused').entries) {
        if (value is Map<String, Object?>) refused[key] = value;
      }
      _loaded = true;
    }
    final db = kernel.db;
    final log = await (db.select(db.opLog)
          ..where((t) => t.seq.isBiggerThanValue(_cursor) & t.tbl.equals('events'))
          ..orderBy([(t) => OrderingTerm.asc(t.seq)]))
        .get();
    if (log.isEmpty) return;
    for (final entry in log) {
      final Op op;
      try {
        final decoded = jsonDecode(entry.opJson);
        if (decoded is! Map) throw const FormatException('op_log op_json is not an object');
        op = Op.fromJson(Map<String, Object?>.from(decoded));
      } on Object catch (e) {
        // One malformed row must not block every later calendar edit.
        _log.warning('Skipping malformed calendar op_log row ${entry.seq}: $e');
        continue;
      }
      if (!_goesUp(op, entry.deviceId)) continue;
      final edit = waiting[op.rowId] ??= WaitingEdit();
      edit.tries = 0;
      if (op.fields.containsKey('reminders')) edit.reminders = true;
      if (op.fields.containsKey('rrule')) edit.repeat = true;
      if (op.kind == OpKind.delete || op.fields['deleted'] == true) edit.deleted = true;
      refused.remove(op.rowId);
    }
    _cursor = log.last.seq;
    _changed = true;
  }

  /// Every device edit, and the Hub's own when it gives an event a calendar
  /// without a Google id (the move into the shared Family calendar, the changed
  /// days of a series that moved). What the Hub pulled from Google always has
  /// its id.
  static bool _goesUp(Op op, String deviceId) =>
      deviceId != DeviceIdentity.hub.deviceId || (op.fields['source_id'] != null && op.fields['remote_id'] == null);

  void add(String id) {
    waiting[id] = WaitingEdit();
    _changed = true;
  }

  /// Google has it, or there is nothing to send.
  void done(String id) {
    if (waiting.remove(id) != null) _changed = true;
  }

  /// It stays, behind the ones that haven't failed.
  void failed(String id) {
    waiting[id]?.tries++;
    _changed = true;
  }

  void refuse(String id, Map<String, Object?> why) {
    waiting.remove(id);
    refused[id] = why;
    _changed = true;
  }

  void forgetRefusals(bool Function(String id, Map<String, Object?> why) test) {
    final before = refused.length;
    refused.removeWhere(test);
    if (refused.length != before) _changed = true;
  }

  Future<void> save() async {
    if (!_changed) return;
    // Clear the dirty flag only after the write succeeds: a failed save must
    // keep the queued edits and cursor so the next run retries (HUB-11).
    final data = {
      'cursor': _cursor,
      'waiting': {for (final MapEntry(:key, :value) in waiting.entries) key: value.toJson()},
      'refused': refused,
    };
    await jobs.write(stateId, data: data);
    _changed = false;
  }
}
