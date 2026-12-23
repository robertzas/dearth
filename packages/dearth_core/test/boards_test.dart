import 'package:dearth_core/dearth_core.dart';
import 'package:test/test.dart';

const _today = LocalDate(2026, 12, 22);

Routine _row({String kind = 'first_then', String? date, String steps = '[{"id":"a","title":"Brush teeth","emoji":"🪥"},{"id":"b","title":"Story","emoji":"📖"}]', bool deleted = false}) =>
    Routine.fromJson({
      'id': kidBoardId('p-ava'),
      'title': 'Which one?',
      'emoji': null,
      'kind': kind,
      'profileIds': '["p-ava"]',
      'steps': steps,
      'rrule': 'FREQ=DAILY',
      'anchorDate': date ?? _today.iso,
      'startTime': null,
      'active': false,
      'sortKey': 'm',
      'coverBlob': null,
      'deleted': deleted,
      'syncClock': '{}',
      'syncHlc': '',
      'syncSeq': 0,
    });

RoutineRun _run(String done) => RoutineRun.fromJson({
      'id': routineRunId(kidBoardId('p-ava'), _today, 'p-ava'),
      'routineId': kidBoardId('p-ava'),
      'date': _today.iso,
      'profileId': 'p-ava',
      'doneSteps': done,
      'status': 'running',
      'startedMs': null,
      'completedMs': null,
      'deleted': false,
      'syncClock': '{}',
      'syncHlc': '',
      'syncSeq': 0,
    });

void main() {
  group('FR-KID-09: First–Then', () {
    test('"then" waits for "first"; a done card comes back with a tap', () {
      final fresh = KidBoard.of(_row(), null, _today)!;
      expect(fresh.current, 0);
      expect(fresh.tap(1), isNull, reason: 'the story waits');
      expect(fresh.tap(0), ['a']);

      final half = KidBoard.of(_row(), _run('["a"]'), _today)!;
      expect(half.current, 1);
      expect(half.finished, isFalse);
      expect(half.tap(0), isEmpty, reason: 'not done after all');
      expect(half.tap(1), ['a', 'b']);

      final done = KidBoard.of(_row(), _run('["a","b"]'), _today)!;
      expect(done.finished, isTrue);
      expect(done.tap(1), ['a']);
      expect(done.tap(0), isEmpty);
    });

    test('a board lasts the day it was made, until it is put away', () {
      expect(KidBoard.of(null, null, _today), isNull);
      expect(KidBoard.of(_row(date: _today.addDays(-1).iso), null, _today), isNull);
      expect(KidBoard.of(_row(deleted: true), null, _today), isNull);
      expect(KidBoard.of(_row(kind: 'bedtime'), null, _today), isNull, reason: 'a routine is not a board');
      expect(KidBoard.of(_row(steps: '[{"id":"a","title":"Nap"}]'), null, _today), isNull);
    });

    test('taps on an earlier board of the day do not count on this one', () {
      expect(KidBoard.of(_row(), _run('["old-1","old-2"]'), _today)!.current, 0);
    });
  });

  test('FR-KID-10: a choice is one picture, and she may change her mind', () {
    final open = KidBoard.of(_row(kind: 'choice'), null, _today)!;
    expect(open.picked, isNull);
    expect(open.tap(1), ['b']);
    final picked = KidBoard.of(_row(kind: 'choice'), _run('["b"]'), _today)!;
    expect(picked.picked!.title, 'Story');
    expect(picked.finished, isFalse);
    expect(picked.tap(1), isNull);
    expect(picked.tap(0), ['a']);
  });

  test('a kid’s-room display may write what she taps, not the board', () {
    expect(kSyncTables['routine_runs']!.kidWritable, isTrue);
    expect(kSyncTables['routines']!.kidWritable, isFalse);
    expect(roleReceivesTable(DeviceRole.kidRoom, 'routines'), isTrue);
  });

  test('every picture and question we offer is spoken, and has a picture', () {
    for (final p in kBoardPictures) {
      expect(kVoiceLines[boardItemClip(p.title)], p.line);
    }
    for (final q in kBoardQuestions) {
      expect(kVoiceLines, contains(boardQuestionClip(q.title)));
      expect(q.pictures.length, greaterThanOrEqualTo(6));
      for (final (title, emoji) in q.pictures) {
        expect(kVoiceLines, contains(boardItemClip(title)), reason: title);
        expect(emoji, isNotEmpty);
      }
    }
    for (final c in [kBoardFirstClip, kBoardThenClip, kBoardDoneClip]) {
      expect(kVoiceLines, contains(c));
    }
    expect({for (final p in kBoardPictures) voiceSlug(p.title)}, hasLength(kBoardPictures.length), reason: 'a clip each');
    expect(boardItemClip(' banana '), wordNamed('banana').clip);
    expect(boardItemClip('Grandma’s house'), isNull);
  });
}
