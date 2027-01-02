import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'helpers.dart';

const _ics = '''
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//Test//EN
BEGIN:VEVENT
UID:swim-1@school.test
DTSTAMP:20260901T120000Z
DTSTART;TZID=America/Denver:20261006T170000
DTEND;TZID=America/Denver:20261006T180000
RRULE:FREQ=WEEKLY;BYDAY=TU;COUNT=6
EXDATE;TZID=America/Denver:20261013T170000
SUMMARY:Swim lesson\\, level 2
LOCATION:Rec Center\\; Pool B
DESCRIPTION:Bring goggles.\\nAnd a towel.
BEGIN:VALARM
TRIGGER:-PT30M
ACTION:DISPLAY
DESCRIPTION:Reminder
END:VALARM
END:VEVENT
BEGIN:VEVENT
UID:swim-1@school.test
RECURRENCE-ID;TZID=America/Denver:20261020T170000
DTSTART;TZID=America/Denver:20261020T180000
DTEND;TZID=America/Denver:20261020T190000
SUMMARY:Swim lesson (moved)
END:VEVENT
BEGIN:VEVENT
UID:no-school@district.test
DTSTART;VALUE=DATE:20261009
DTEND;VALUE=DATE:20261010
SUMMARY:No school – teacher work day
END:VEVENT
BEGIN:VEVENT
UID:long-title@district.test
DTSTART:20261015T150000Z
DURATION:PT1H30M
SUMMARY:Parent-teacher conferences for the whole elementary school and the pre
 school wing
STATUS:CANCELLED
END:VEVENT
END:VCALENDAR
''';

const _icsSplit = '''
BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:piano@club.test
DTSTART;TZID=America/Denver:20261001T160000
DTEND;TZID=America/Denver:20261001T163000
RRULE:FREQ=WEEKLY;BYDAY=TH;COUNT=6
SUMMARY:Piano
END:VEVENT
BEGIN:VEVENT
UID:piano@club.test
RECURRENCE-ID;RANGE=THISANDFUTURE;TZID=America/Denver:20261022T160000
DTSTART;TZID=America/Denver:20261022T170000
DTEND;TZID=America/Denver:20261022T173000
SUMMARY:Piano (new time)
END:VEVENT
BEGIN:VEVENT
UID:piano@club.test
RECURRENCE-ID;TZID=America/Denver:20261029T160000
DTSTART;TZID=America/Denver:20261030T160000
DTEND;TZID=America/Denver:20261030T163000
SUMMARY:Piano (moved)
END:VEVENT
BEGIN:VEVENT
UID:books@club.test
DTSTART;TZID=America/Denver:20261007T190000
DTEND;TZID=America/Denver:20261007T200000
RDATE;TZID=America/Denver:20261021T190000,20261104T190000
EXDATE;TZID=America/Denver:20261104T190000
SUMMARY:Book club
END:VEVENT
END:VCALENDAR
''';

const _icsTwoSplits = '''
BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:band@club.test
DTSTART;TZID=America/Denver:20261001T160000
DTEND;TZID=America/Denver:20261001T163000
RRULE:FREQ=WEEKLY;BYDAY=TH;COUNT=8
SUMMARY:Band
END:VEVENT
BEGIN:VEVENT
UID:band@club.test
RECURRENCE-ID;RANGE=THISANDFUTURE;TZID=America/Denver:20261022T160000
DTSTART;TZID=America/Denver:20261022T170000
DTEND;TZID=America/Denver:20261022T173000
SUMMARY:Band (5pm)
END:VEVENT
BEGIN:VEVENT
UID:band@club.test
RECURRENCE-ID;RANGE=THISANDFUTURE;TZID=America/Denver:20261105T160000
DTSTART;TZID=America/Denver:20261105T180000
DTEND;TZID=America/Denver:20261105T183000
SUMMARY:Band (6pm)
END:VEVENT
END:VCALENDAR
''';

const _icsUntilSplit = '''
BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:until@club.test
DTSTART;TZID=America/Denver:20261001T160000
DTEND;TZID=America/Denver:20261001T163000
RRULE:FREQ=WEEKLY;BYDAY=TH;UNTIL=20261231T235959Z
SUMMARY:Until
END:VEVENT
BEGIN:VEVENT
UID:until@club.test
RECURRENCE-ID;RANGE=THISANDFUTURE;TZID=America/Denver:20261022T160000
DTSTART;TZID=America/Denver:20261022T170000
DTEND;TZID=America/Denver:20261022T173000
SUMMARY:Until (5pm)
END:VEVENT
END:VCALENDAR
''';

Event _row(RemoteEvent d) {
  final f = d.toFields('src1');
  return Event(
    id: RemoteEvent.localId('src1', d.remoteId),
    syncClock: '{}', syncHlc: '', syncSeq: 0, deleted: false, //
    sourceId: 'src1', title: d.title, startMs: d.startMs, endMs: d.endMs, allDay: d.allDay,
    startDate: d.startDate, endDate: d.endDate, tz: d.tz, rrule: d.rrule,
    exdates: encodeJson(d.exdates), recurringParentId: f['recurring_parent_id'] as String?,
    originalStartMs: d.originalStartMs, countdown: false, reminders: '[]', profileIds: '[]', status: d.status,
  );
}

void main() {
  group('ICS: RDATE and RANGE=THISANDFUTURE (FR-CAL-01)', () {
    final denver = HouseholdTime.named('America/Denver');
    List<String> shownFrom(String ics, String prefix) => [
          for (final o in RecurrenceExpander(denver).expand(
            parseIcs(ics, defaultTz: 'America/Denver').map(_row),
            fromMs: denver.msAt(const LocalDate(2026, 9, 1), 0),
            toMs: denver.msAt(const LocalDate(2026, 12, 31), 0),
          ))
            if (o.event.title.startsWith(prefix)) '${denver.dateOfMs(o.startMs).month}/${denver.dateOfMs(o.startMs).day}@${denver.minuteOfDay(o.startMs) ~/ 60} ${o.event.title}',
        ];
    List<String> shown(String prefix) => shownFrom(_icsSplit, prefix);

    test('THISANDFUTURE ends the series and starts the rest anew, keeping later overrides', () {
      expect(shown('Piano'), [
        '10/1@16 Piano',
        '10/8@16 Piano',
        '10/15@16 Piano',
        '10/22@17 Piano (new time)',
        '10/30@16 Piano (moved)',
        '11/5@17 Piano (new time)',
      ]);
    });

    test('a second THISANDFUTURE split cuts the piece the first one started', () {
      expect(shownFrom(_icsTwoSplits, 'Band'), [
        '10/1@16 Band',
        '10/8@16 Band',
        '10/15@16 Band',
        '10/22@17 Band (5pm)',
        '10/29@17 Band (5pm)',
        '11/5@18 Band (6pm)',
        '11/12@18 Band (6pm)',
        '11/19@18 Band (6pm)',
      ]);
    });

    test('THISANDFUTURE on an UNTIL-only master keeps the UNTIL', () {
      final drafts = parseIcs(_icsUntilSplit, defaultTz: 'America/Denver');
      final split = drafts.firstWhere((d) => d.remoteId.contains('#'));
      expect(split.rrule, 'FREQ=WEEKLY;BYDAY=TH;UNTIL=20261231T235959Z');
      expect(shownFrom(_icsUntilSplit, 'Until').last, '12/24@17 Until (5pm)');
    });

    test('RDATEs are extra events; EXDATE still removes one', () {
      expect(shown('Book'), ['10/7@19 Book club', '10/21@19 Book club']);
    });
  });

  group('ICS (FR-CAL-01)', () {
    final drafts = parseIcs(_ics, defaultTz: 'America/Denver');
    final denver = HouseholdTime.named('America/Denver');

    test('parses timed recurring masters with TZID, EXDATE and escapes; skips alarms', () {
      final swim = drafts.firstWhere((d) => d.remoteId == 'swim-1@school.test');
      expect(swim.title, 'Swim lesson, level 2');
      expect(swim.location, 'Rec Center; Pool B');
      expect(swim.notes, 'Bring goggles.\nAnd a towel.');
      expect(swim.rrule, 'FREQ=WEEKLY;BYDAY=TU;COUNT=6');
      expect(denver.minuteOfDay(swim.startMs), 17 * 60);
      expect(swim.endMs - swim.startMs, 3600000);
      expect(swim.exdates.single, denver.msAt(const LocalDate(2026, 10, 13), 17));
      expect(swim.tz, 'America/Denver');
    });

    test('RECURRENCE-ID overrides map to the master', () {
      final moved = drafts.firstWhere((d) => d.remoteId.startsWith('swim-1@school.test#'));
      expect(moved.recurringRemoteId, 'swim-1@school.test');
      expect(moved.originalStartMs, denver.msAt(const LocalDate(2026, 10, 20), 17));
      final fields = moved.toFields('src1');
      expect(fields['recurring_parent_id'], RemoteEvent.localId('src1', 'swim-1@school.test'));
    });

    test('all-day DATE values, folded lines, DURATION and cancellations', () {
      final day = drafts.firstWhere((d) => d.remoteId == 'no-school@district.test');
      expect(day.allDay, isTrue);
      expect(day.startDate, '2026-10-09');
      expect(day.endDate, '2026-10-10');
      final conf = drafts.firstWhere((d) => d.remoteId == 'long-title@district.test');
      expect(conf.title, endsWith('preschool wing'));
      expect(conf.endMs - conf.startMs, 90 * 60000);
      expect(conf.isCancelled, isTrue);
    });

    test('expanding imported events honors EXDATE and the moved instance', () {
      final occ = RecurrenceExpander(denver).expand(
        drafts.map(_row),
        fromMs: denver.msAt(const LocalDate(2026, 10, 1), 0),
        toMs: denver.msAt(const LocalDate(2026, 11, 30), 0),
      );
      final swims = occ.where((o) => o.event.title.startsWith('Swim')).map((o) => '${denver.dateOfMs(o.startMs).day}@${denver.minuteOfDay(o.startMs) ~/ 60}').toList();
      expect(swims, ['6@17', '20@18', '27@17', '3@17', '10@17']);
    });
  });

  group('Google Calendar', () {
    test('maps timed, all-day, recurring and exception events', () {
      final timed = eventFromGoogle({
        'id': 'abc',
        'etag': '"3"',
        'status': 'confirmed',
        'summary': 'Dentist',
        'start': {'dateTime': '2026-10-06T15:30:00-06:00', 'timeZone': 'America/Denver'},
        'end': {'dateTime': '2026-10-06T16:30:00-06:00', 'timeZone': 'America/Denver'},
        'updated': '2026-10-01T10:00:00.000Z',
      }, defaultTz: 'UTC');
      expect(timed.startMs, DateTime.parse('2026-10-06T21:30:00Z').millisecondsSinceEpoch);
      expect(timed.etag, '"3"');
      expect(timed.tz, 'America/Denver');

      final allDay = eventFromGoogle({
        'id': 'b',
        'summary': 'Trip',
        'start': {'date': '2026-10-10'},
        'end': {'date': '2026-10-13'},
      }, defaultTz: 'America/Denver');
      expect(allDay.allDay, isTrue);
      expect(allDay.endDate, '2026-10-13');

      final master = eventFromGoogle({
        'id': 'm',
        'summary': 'Soccer',
        'start': {'dateTime': '2026-10-03T09:00:00-06:00', 'timeZone': 'America/Denver'},
        'end': {'dateTime': '2026-10-03T10:00:00-06:00', 'timeZone': 'America/Denver'},
        'recurrence': ['RRULE:FREQ=WEEKLY;BYDAY=SA', 'EXDATE;TZID=America/Denver:20261010T090000'],
      }, defaultTz: 'UTC');
      expect(master.rrule, 'FREQ=WEEKLY;BYDAY=SA');
      expect(master.exdates.single, DateTime.parse('2026-10-10T15:00:00Z').millisecondsSinceEpoch);

      final cancelled = eventFromGoogle({
        'id': 'm_20261017T150000Z',
        'status': 'cancelled',
        'recurringEventId': 'm',
        'originalStartTime': {'dateTime': '2026-10-17T09:00:00-06:00'},
      }, defaultTz: 'UTC');
      expect(cancelled.isCancelled, isTrue);
      expect(cancelled.recurringRemoteId, 'm');
      // What Google left out isn't written over what the row has.
      expect(cancelled.toFields('g').keys, isNot(anyElement(isIn(['title', 'start_ms', 'end_ms', 'all_day', 'location', 'notes', 'reminders']))));
      expect(cancelled.toFields('g'), allOf(containsPair('status', 'cancelled'), containsPair('original_start_ms', DateTime.parse('2026-10-17T15:00:00Z').millisecondsSinceEpoch)));
    });

    test('incremental sync pages, 410 → SyncTokenExpired, 412 → EtagConflict', () async {
      final f = fakeFetcher({
        (r) => r.url.path.endsWith('/events') && r.url.queryParameters['syncToken'] == 'stale': (_) => http.Response('gone', 410),
        (r) => r.url.path.endsWith('/events') && r.url.queryParameters['pageToken'] == null && r.method == 'GET': (_) => json({
              'items': [
                {'id': 'e1', 'summary': 'A', 'start': {'date': '2026-10-02'}, 'end': {'date': '2026-10-03'}},
              ],
              'nextPageToken': 'p2',
            }),
        (r) => r.url.queryParameters['pageToken'] == 'p2': (_) => json({'items': <Object>[], 'nextSyncToken': 'sync-1'}),
        (r) => r.method == 'PATCH': (_) => http.Response('precondition', 412),
      });
      final api = GoogleCalendarApi(f, () async => 'tok', defaultTz: 'America/Denver');
      final p1 = await api.listEvents('primary', timeMinMs: 0);
      expect(p1.events.single.remoteId, 'e1');
      expect(p1.nextPageToken, 'p2');
      final p2 = await api.listEvents('primary', pageToken: 'p2');
      expect(p2.nextSyncToken, 'sync-1');
      expect(() => api.listEvents('primary', syncToken: 'stale'), throwsA(isA<SyncTokenExpired>()));
      expect(() => api.patch('primary', 'e1', {'summary': 'B'}, etag: '"1"'), throwsA(isA<EtagConflict>()));
    });

    test('OAuth URL, PKCE and token exchange', () async {
      final f = fakeFetcher({
        path('/token'): (r) {
          expect(r.bodyFields['grant_type'], 'authorization_code');
          expect(r.bodyFields['code_verifier'], 'v' * 64);
          return json({'access_token': 'a', 'refresh_token': 'r', 'expires_in': 3600, 'scope': 's'});
        },
      });
      final oauth = GoogleOAuth(f, clientId: 'cid', clientSecret: 'sec');
      final url = oauth.authorizationUrl(redirectUri: 'https://hub.test/cb', state: 'st', scopes: GoogleOAuth.calendarScopes, codeChallenge: pkceChallenge('v' * 64));
      expect(url.queryParameters['access_type'], 'offline');
      expect(url.queryParameters['code_challenge_method'], 'S256');
      final tokens = await oauth.exchangeCode('code', redirectUri: 'https://hub.test/cb', codeVerifier: 'v' * 64);
      expect(tokens.refreshToken, 'r');
      expect(OAuthTokens.fromJson(tokens.toJson()).accessToken, 'a');
      // RFC 7636 appendix B vector.
      expect(pkceChallenge('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'), 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM');
    });

    test('FR-CAL-20: Google reminders map to wall leads and back', () {
      Map<String, Object?> popup(int m) => {'method': 'popup', 'minutes': m};
      // Timed: popups are leads; email stays on Google; useDefault follows the calendar.
      final r = {'useDefault': false, 'overrides': [popup(30), {'method': 'email', 'minutes': 1440}, popup(10)]};
      expect(remindersFromGoogle(r, allDay: false), '[10,30]');
      expect(keptRemindersFromGoogle(r), [{'method': 'email', 'minutes': 1440}]);
      expect(remindersFromGoogle({'useDefault': true}, allDay: false), kCalendarReminders);
      expect(remindersFromGoogle(null, allDay: false), isNull, reason: 'none listed: leave the row alone');
      expect(remindersFromGoogle({'useDefault': false}, allDay: false), '[]');
      // All-day: Google counts from midnight, the wall from 8:00 that morning.
      expect(remindersFromGoogle({'useDefault': false, 'overrides': [popup(900), popup(360)]}, allDay: true), '[840,1380]');
      expect(remindersFromGoogle({'useDefault': false, 'overrides': [popup(-540)]}, allDay: true), '[0]', reason: '"on the day at 9 am" → morning of');

      expect(googleReminders('[10,30]', allDay: false, kept: [{'method': 'email', 'minutes': 1440}]), {
        'useDefault': false,
        'overrides': [popup(10), popup(30), {'method': 'email', 'minutes': 1440}],
      });
      expect(googleReminders(kCalendarReminders, allDay: false), {'useDefault': true});
      expect(googleReminders('[]', allDay: false), {'useDefault': false, 'overrides': <Object?>[]});
      // "Morning of" has no Google form: it stays on the wall only.
      expect(googleReminders('[0,840,1440]', allDay: true), {'useDefault': false, 'overrides': [popup(360), popup(960)]});
      expect(wallOnlyReminders('[0,840]', allDay: true), [0]);
      expect(wallOnlyReminders('[0,5]', allDay: false), isEmpty);
      expect((googleReminders('[0,5,10,15,30,60,120]', allDay: false)['overrides']! as List).length, 5, reason: 'Google allows five');

      final ev = eventFromGoogle({
        'id': 'r',
        'summary': 'Swim',
        'start': {'dateTime': '2026-10-06T15:30:00-06:00'},
        'end': {'dateTime': '2026-10-06T16:30:00-06:00'},
        'reminders': r,
      }, defaultTz: 'America/Denver');
      expect(ev.toFields('g')['reminders'], '[10,30]');
      expect(eventFromGoogle({'id': 'n', 'start': {'date': '2026-10-06'}, 'end': {'date': '2026-10-07'}}, defaultTz: 'UTC').toFields('g').containsKey('reminders'), isFalse);
    });

    test('instance ids follow Google: the series id and the original start', () {
      expect(googleInstanceId('m', originalStartMs: DateTime.parse('2026-10-17T15:00:00Z').millisecondsSinceEpoch), 'm_20261017T150000Z');
      expect(googleInstanceId('m', originalStartMs: 0, allDayDate: '2026-10-17'), 'm_20261017');
    });

    test('FR-CAL-04: makes a calendar and shares it', () async {
      final log = <http.Request>[];
      final f = fakeFetcher(log: log, {
        (r) => r.method == 'POST' && r.url.path.endsWith('/calendars'): (r) {
          expect(jsonDecode(r.body), {'summary': 'Family', 'timeZone': 'America/Denver'});
          return json({'id': 'fam@group.calendar.google.com', 'summary': 'Family'});
        },
        (r) => r.url.path.endsWith('/acl'): (r) {
          expect(r.url.queryParameters['sendNotifications'], 'true');
          expect(jsonDecode(r.body), {'role': 'writer', 'scope': {'type': 'user', 'value': 'b@example.com'}});
          return json({'id': 'user:b@example.com', 'role': 'writer'});
        },
      });
      final api = GoogleCalendarApi(f, () async => 'tok');
      final id = await api.createCalendar('Family', timeZone: 'America/Denver');
      expect(id, 'fam@group.calendar.google.com');
      await api.share(id, 'b@example.com');
      expect(log.map((r) => '${r.method} ${Uri.decodeComponent(r.url.path)}'), [
        'POST /calendar/v3/calendars',
        'POST /calendar/v3/calendars/fam@group.calendar.google.com/acl',
      ]);
    });

    test('outbound body round-trips through the importer', () {
      final ev = Event(
        id: 'x', syncClock: '{}', syncHlc: '', syncSeq: 0, deleted: false, sourceId: 'g', title: 'Park', //
        startMs: DateTime.utc(2026, 10, 3, 16).millisecondsSinceEpoch, endMs: DateTime.utc(2026, 10, 3, 17).millisecondsSinceEpoch,
        allDay: false, exdates: '[]', countdown: false, reminders: '[]', profileIds: '[]', status: 'confirmed', rrule: 'FREQ=WEEKLY',
      );
      final body = googleBodyFromEvent(ev, householdTz: 'America/Denver');
      expect((body['start']! as Map)['timeZone'], 'America/Denver');
      expect((body['recurrence']! as List).first, 'RRULE:FREQ=WEEKLY');
      final back = eventFromGoogle({'id': 'x', ...body}, defaultTz: 'UTC');
      expect(back.startMs, ev.startMs);
    });

    test('deleted days go to Google the way the series starts: at a time, or on a date', () {
      final denver = HouseholdTime.named('America/Denver');
      // The clocks change on November 1.
      const days = [LocalDate(2026, 10, 10), LocalDate(2026, 11, 7)];
      const first = LocalDate(2026, 10, 3);
      for (final allDay in [false, true]) {
        final skipped = [for (final d in days) allDay ? denver.startOfDayMs(d) : denver.msAt(d, 9)];
        final body = googleBodyFromEvent(
          Event(
            id: 'x', syncClock: '{}', syncHlc: '', syncSeq: 0, deleted: false, sourceId: 'g', title: 'Park', //
            startMs: allDay ? denver.startOfDayMs(first) : denver.msAt(first, 9), endMs: allDay ? denver.startOfDayMs(first.addDays(1)) : denver.msAt(first, 10),
            startDate: allDay ? first.iso : null, endDate: allDay ? first.addDays(1).iso : null, allDay: allDay, //
            exdates: '$skipped', countdown: false, reminders: '[]', profileIds: '[]', status: 'confirmed', rrule: 'FREQ=WEEKLY',
          ),
          householdTz: 'America/Denver',
        );
        expect((body['recurrence']! as List).last, allDay ? 'EXDATE;VALUE=DATE:20261010,20261107' : 'EXDATE:20261010T150000Z,20261107T160000Z');
        expect(eventFromGoogle({'id': 'x', ...body}, defaultTz: 'America/Denver').exdates, skipped);
      }
    });
  });

  group('photos', () {
    test('Amazon share links parse across marketplaces', () {
      expect(AmazonShareLink.parse('https://www.amazon.com/photos/share/AbCdEfGhIjKlMnOp1234')!.shareId, 'AbCdEfGhIjKlMnOp1234');
      expect(AmazonShareLink.parse('https://www.amazon.co.uk/photos/share/AbCdEfGhIjKlMnOp1234')!.tld, 'co.uk');
      expect(AmazonShareLink.parse('https://amazon.com/clouddrive/share/AbCdEfGhIjKlMnOp1234'), isNotNull);
      expect(AmazonShareLink.parse('https://evil.test/photos/share/AbCdEfGhIjKlMnOp1234'), isNull);
      // The links the Photos app makes today: a group share token, dot and all.
      final shared = AmazonShareLink.parse('https://www.amazon.com/photos/shared/GrOuPiD1234567890ab.SeCrEtToKeN987')!;
      expect((shared.isGroup, shared.shareId, shared.groupId), (true, 'GrOuPiD1234567890ab.SeCrEtToKeN987', 'GrOuPiD1234567890ab'));
      expect(AmazonShareLink.parse('https://www.amazon.com/photos/groups/share/GrOuPiD1234567890ab.SeCrEtToKeN987')!.isGroup, isTrue);
      expect(AmazonShareLink.parse('https://www.amazon.com/photos/share/AbCdEfGhIjKlMnOp1234')!.isGroup, isFalse);
      // Collaborative albums need a signed-in viewer.
      expect(AmazonShareLink.parse('https://www.amazon.com/photos/shared/album/AbCdEfGhIjKlMnOp1234'), isNull);
      expect(AmazonShareLink.parse('https://www.amazon.com/photos/share/AbCd.EfGhIjKlMnOp1234'), isNull, reason: 'share ids have no dot');
    });

    test('one album pasted twice, however the link was copied, is one source', () {
      String? amazon(String url) => photoSourceKey('amazon', {'shareUrl': url});
      const link = 'https://www.amazon.com/photos/shared/GrOuPiD1234567890ab.SeCrEtToKeN987';
      expect(amazon('$link?_encoding=UTF8&ref=share'), amazon(link));
      expect(amazon(' $link/ '), amazon(link));
      expect(amazon('https://amazon.com/photos/groups/share/GrOuPiD1234567890ab.SeCrEtToKeN987'), amazon(link));
      expect(amazon('https://www.amazon.com/photos/share/AbCdEfGhIjKlMnOp1234'), isNot(amazon(link)));
      expect(amazon('https://www.amazon.co.uk/photos/share/AbCdEfGhIjKlMnOp1234'), isNot(amazon('https://www.amazon.com/photos/share/AbCdEfGhIjKlMnOp1234')));
      expect(amazon('not a link'), isNull);
      expect(photoSourceKey('folder', {'path': '/photos/family/'}), photoSourceKey('folder', {'path': '/photos/family'}));
      expect(photoSourceKey('immich', {'url': 'http://nas:2283/', 'albumIds': ['b', 'a']}), photoSourceKey('immich', {'url': 'http://NAS:2283', 'albumIds': ['a', 'b']}));
      expect(photoSourceKey('google', const {}), isNull, reason: 'every Google pick is its own');
    });

    test('Amazon shared album listing descends into the album node and pages', () async {
      final f = fakeFetcher({
        pathEnds('/shares/AbCdEfGhIjKlMnOp1234'): (_) => json({'nodeInfo': {'id': 'root', 'name': 'Dearth Frame'}}),
        (r) => r.url.path.endsWith('/nodes/root/children'): (_) => json({'count': 1, 'data': [
              {'id': 'album1', 'kind': 'FOLDER'},
            ]}),
        (r) => r.url.path.endsWith('/nodes/album1/children') && r.url.queryParameters['limit'] == '1': (_) => json({'data': [
              {'id': 'p1', 'kind': 'FILE', 'contentProperties': {'contentType': 'image/jpeg', 'image': {'width': 4032, 'height': 3024}}},
            ]}),
        (r) => r.url.path.endsWith('/nodes/album1/children') && r.url.queryParameters['offset'] == '0': (_) => json({'count': 2, 'data': [
              {'id': 'p1', 'ownerId': 'O1', 'kind': 'FILE', 'contentProperties': {'contentType': 'image/jpeg', 'image': {'width': 4032, 'height': 3024, 'dateTimeOriginal': '2024-07-04T12:00:00.000Z'}}},
              {'id': 'v1', 'kind': 'FILE', 'contentProperties': {'contentType': 'video/mp4'}},
            ]}),
        (r) => r.url.path.endsWith('/nodes/album1/children') && r.url.queryParameters['offset'] == '2': (_) => json({'count': 2, 'data': <Object>[]}),
      });
      final link = AmazonShareLink.parse('https://www.amazon.com/photos/share/AbCdEfGhIjKlMnOp1234')!;
      final (title, photos) = await AmazonSharedAlbum(f, pageDelay: Duration.zero).list(link);
      expect(title, 'Dearth Frame');
      expect(photos.single.remoteId, 'p1');
      expect(photos.single.downloadUrl.host, 'thumbnails-photos.amazon.com');
      expect(photos.single.downloadUrl.queryParameters['ownerId'], 'O1');
      expect(photos.single.takenMs, DateTime.utc(2024, 7, 4, 12).millisecondsSinceEpoch);
    });

    test('Amazon share walks every nested album and dedupes shared photos', () async {
      Map<String, Object?> photo(String id) => {'id': id, 'kind': 'FILE', 'contentProperties': {'contentType': 'image/jpeg', 'image': <String, Object?>{}}};
      final f = fakeFetcher({
        pathEnds('/shares/GrOuPsHaRe12345'): (_) => json({'nodeInfo': {'id': 'group', 'name': 'Family'}}),
        pathEnds('/nodes/group/children'): (_) => json({'count': 3, 'data': [
              {'id': 'a1', 'kind': 'ALBUM'},
              {'id': 'a2', 'kind': 'ALBUM'},
              photo('loose'),
            ]}),
        pathEnds('/nodes/a1/children'): (_) => json({'count': 2, 'data': [photo('p1'), photo('both')]}),
        pathEnds('/nodes/a2/children'): (_) => json({'count': 2, 'data': [photo('both'), {'id': 'sub', 'kind': 'FOLDER'}]}),
        pathEnds('/nodes/sub/children'): (_) => json({'count': 1, 'data': [photo('p2')]}),
      });
      final link = AmazonShareLink.parse('https://www.amazon.com/photos/share/GrOuPsHaRe12345')!;
      final (title, photos) = await AmazonSharedAlbum(f, pageDelay: Duration.zero).list(link);
      expect(title, 'Family');
      expect(photos.map((p) => p.remoteId), unorderedEquals(['loose', 'p1', 'both', 'p2']));
    });

    test('Amazon group share link (…/photos/shared/{token}): named by the groups service, photos from the group search', () async {
      final log = <http.Request>[];
      final f = fakeFetcher({
        path('/cdrs/drive/v2/photosGroups/shares/GrOuPiD1234567890ab.SeCrEtToKeN987'): (_) => http.Response(fixture('amazon_group_share.json'), 200),
        path('/drive/v1/search/groups/GrOuPiD1234567890ab'): (r) {
          expect(r.url.queryParameters, containsPair('groupShareToken', 'GrOuPiD1234567890ab.SeCrEtToKeN987'));
          expect(r.url.queryParameters, containsPair('searchContext', 'groups'));
          expect(r.url.queryParameters, containsPair('resourceVersion', 'V2'), reason: 'V1 nodes have no ownerId');
          return http.Response(fixture('amazon_group_search.json'), 200);
        },
      }, log: log);
      final link = AmazonShareLink.parse('https://www.amazon.com/photos/shared/GrOuPiD1234567890ab.SeCrEtToKeN987')!;
      final (title, photos) = await AmazonSharedAlbum(f, pageDelay: Duration.zero).list(link);
      expect(title, 'October 6, 2026');
      // The album node in the group is skipped; its photo is listed itself.
      final p = photos.single;
      expect(p.remoteId, 'PhOtOnOdE0001');
      expect((p.width, p.height), (4032, 3024));
      expect(p.takenMs, DateTime.utc(2026, 10, 5, 19, 40, 13).millisecondsSinceEpoch);
      // A HEIC original comes back from the thumbnail service as a JPEG.
      expect(p.downloadUrl.host, 'thumbnails-photos.amazon.com');
      expect(p.downloadUrl.queryParameters, {'ownerId': 'A1OWNEREXAMPLE', 'viewBox': '2048', 'groupShareToken': 'GrOuPiD1234567890ab.SeCrEtToKeN987'});
      expect(log.where((r) => r.url.path.contains('/nodes/')), isEmpty, reason: 'group links never use the share endpoints');
    });

    test('M9: Amazon listings report truncation at maxItems and maxContainers', () async {
      Map<String, Object?> photo(String id) => {'id': id, 'kind': 'FILE', 'contentProperties': {'contentType': 'image/jpeg', 'image': <String, Object?>{}}};
      final groupFetcher = fakeFetcher({
        pathEnds('/photosGroups/shares/GrOuPiD1234567890ab.SeCrEtToKeN987'): (_) => json({'name': 'Big'}),
        (r) => r.url.path.contains('/search/groups/'): (_) => json({
              'count': 3,
              'data': [for (final id in ['p1', 'p2', 'p3']) photo(id)],
            }),
      });
      final groupLink = AmazonShareLink.parse('https://www.amazon.com/photos/shared/GrOuPiD1234567890ab.SeCrEtToKeN987')!;
      final group = await AmazonSharedAlbum(groupFetcher, pageDelay: Duration.zero).listWithTruncation(groupLink, maxItems: 2);
      expect(group.photos.map((p) => p.remoteId), ['p1', 'p2']);
      expect(group.truncated, isTrue);

      final albumFetcher = fakeFetcher({
        pathEnds('/shares/AbCdEfGhIjKlMnOp1234'): (_) => json({'nodeInfo': {'id': 'root', 'name': 'Big'}}),
        pathEnds('/nodes/root/children'): (_) => json({
              'count': 2,
              'data': [
                {'id': 'a1', 'kind': 'FOLDER'},
                {'id': 'a2', 'kind': 'FOLDER'},
              ],
            }),
        pathEnds('/nodes/a1/children'): (_) => json({
              'count': 1,
              'data': [photo('p1')],
            }),
        pathEnds('/nodes/a2/children'): (_) => json({
              'count': 1,
              'data': [photo('p2')],
            }),
      });
      final albumLink = AmazonShareLink.parse('https://www.amazon.com/photos/share/AbCdEfGhIjKlMnOp1234')!;
      final album = await AmazonSharedAlbum(albumFetcher, pageDelay: Duration.zero).listWithTruncation(albumLink, maxContainers: 1);
      expect(album.photos, isEmpty);
      expect(album.truncated, isTrue);
    });

    test('M9: Amazon shared album pagination stops on a repeated page with no count', () async {
      final requests = <http.Request>[];
      final f = fakeFetcher({
        pathEnds('/shares/AbCdEfGhIjKlMnOp1234'): (_) => json({'nodeInfo': {'id': 'root', 'name': 'Loop'}}),
        pathEnds('/nodes/root/children'): (_) => json({
              'data': [
                {'id': 'p1', 'kind': 'FILE', 'contentProperties': {'contentType': 'image/jpeg', 'image': <String, Object?>{}}},
              ],
            }),
      }, log: requests);
      final link = AmazonShareLink.parse('https://www.amazon.com/photos/share/AbCdEfGhIjKlMnOp1234')!;
      await expectLater(
        AmazonSharedAlbum(f, pageDelay: Duration.zero).list(link, maxItems: 5).timeout(const Duration(seconds: 5)),
        throwsA(isA<ProviderException>()),
      );
      expect(requests.where((r) => r.url.path.endsWith('/nodes/root/children')), hasLength(2), reason: 'stops at the first repeated page');
    });

    test('M9: Amazon group pagination stops on a repeated page with no count', () async {
      final requests = <http.Request>[];
      final f = fakeFetcher({
        pathEnds('/photosGroups/shares/GrOuPiD1234567890ab.SeCrEtToKeN987'): (_) => json({'name': 'Loop'}),
        (r) => r.url.path.contains('/search/groups/'): (_) => json({
              'data': [
                {'id': 'PhOtOnOdE0001', 'kind': 'FILE', 'contentProperties': {'contentType': 'image/jpeg', 'image': <String, Object?>{}}},
              ],
            }),
      }, log: requests);
      final link = AmazonShareLink.parse('https://www.amazon.com/photos/shared/GrOuPiD1234567890ab.SeCrEtToKeN987')!;
      await expectLater(
        AmazonSharedAlbum(f, pageDelay: Duration.zero).list(link, maxItems: 5).timeout(const Duration(seconds: 5)),
        throwsA(isA<ProviderException>()),
      );
      expect(requests.where((r) => r.url.path.contains('/search/groups/')), hasLength(2), reason: 'stops at the first repeated page');
    });

    test('M9: Amazon pagination checks shouldStop between pages', () async {
      var stop = false;
      final requests = <http.Request>[];
      final f = fakeFetcher({
        pathEnds('/shares/AbCdEfGhIjKlMnOp1234'): (_) => json({'nodeInfo': {'id': 'root', 'name': 'Stopped'}}),
        (r) => r.url.path.endsWith('/nodes/root/children'): (r) {
          final offset = int.parse(r.url.queryParameters['offset']!);
          if (offset == 1) stop = true;
          return json({
            'data': [
              {'id': 'p$offset', 'kind': 'FILE', 'contentProperties': {'contentType': 'image/jpeg', 'image': <String, Object?>{}}},
            ],
          });
        },
      }, log: requests);
      final link = AmazonShareLink.parse('https://www.amazon.com/photos/share/AbCdEfGhIjKlMnOp1234')!;
      final (_, photos) = await AmazonSharedAlbum(f, pageDelay: Duration.zero).list(link, maxItems: 100, shouldStop: () => stop).timeout(const Duration(seconds: 5));
      expect(photos.map((p) => p.remoteId), ['p0', 'p1']);
      expect(requests.where((r) => r.url.path.endsWith('/nodes/root/children')), hasLength(2), reason: 'no page is requested after stop');
    });

    test('M9: Amazon group pagination checks shouldStop between pages', () async {
      var stop = false;
      final requests = <http.Request>[];
      final f = fakeFetcher({
        pathEnds('/photosGroups/shares/GrOuPiD1234567890ab.SeCrEtToKeN987'): (_) => json({'name': 'Stopped'}),
        (r) => r.url.path.contains('/search/groups/'): (r) {
          final offset = int.parse(r.url.queryParameters['offset']!);
          if (offset == 1) stop = true;
          return json({
            'data': [
              {'id': 'g$offset', 'kind': 'FILE', 'contentProperties': {'contentType': 'image/jpeg', 'image': <String, Object?>{}}},
            ],
          });
        },
      }, log: requests);
      final link = AmazonShareLink.parse('https://www.amazon.com/photos/shared/GrOuPiD1234567890ab.SeCrEtToKeN987')!;
      final (_, photos) = await AmazonSharedAlbum(f, pageDelay: Duration.zero).list(link, maxItems: 100, shouldStop: () => stop).timeout(const Duration(seconds: 5));
      expect(photos.map((p) => p.remoteId), ['g0', 'g1']);
      expect(requests.where((r) => r.url.path.contains('/search/groups/')), hasLength(2), reason: 'no page is requested after stop');
    });

    test('Immich random sample with exif', () async {
      final f = fakeFetcher({
        path('/api/search/random'): (r) {
          expect(r.headers['x-api-key'], 'key');
          return json([
            {'id': 'a1', 'type': 'IMAGE', 'isFavorite': true, 'exifInfo': {'exifImageWidth': 4000, 'exifImageHeight': 3000, 'city': 'Lake Dillon', 'state': 'Colorado', 'dateTimeOriginal': '2024-07-04T12:00:00.000Z'}},
          ]);
        },
      });
      final photos = await ImmichClient(f, 'https://immich.test/', 'key').random(10);
      expect(photos.single.location, 'Lake Dillon, Colorado');
      expect(photos.single.downloadUrl.toString(), 'https://immich.test/api/assets/a1/thumbnail?size=preview');
      expect(photos.single.favorite, isTrue);
    });
  });

  group('music', () {
    test('YouTube ids from every URL shape', () {
      for (final u in [
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=5',
        'https://youtu.be/dQw4w9WgXcQ',
        'https://music.youtube.com/watch?v=dQw4w9WgXcQ&list=x',
        'https://www.youtube.com/shorts/dQw4w9WgXcQ',
        'https://www.youtube.com/embed/dQw4w9WgXcQ',
        'dQw4w9WgXcQ',
      ]) {
        expect(parseYouTubeId(u), 'dQw4w9WgXcQ', reason: u);
      }
      expect(parseYouTubeId('https://vimeo.com/123'), isNull);
    });

    test('Spotify URIs from share links', () {
      expect(parseSpotifyUri('https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC?si=x'), 'spotify:track:4uLU6hMCjMI75M1A2tKUQC');
      expect(parseSpotifyUri('https://open.spotify.com/intl-de/playlist/37i9dQZF1DX0XUsuxWHRQd'), 'spotify:playlist:37i9dQZF1DX0XUsuxWHRQd');
      expect(parseSpotifyUri('spotify:album:1DFixLWuPkv3KT3TnV35m3'), 'spotify:album:1DFixLWuPkv3KT3TnV35m3');
      expect(parseSpotifyUri('https://example.com/track/x'), isNull);
    });

    test('M2: Spotify play sends JSON bodies for playlists and tracks', () async {
      final requests = <http.Request>[];
      final f = fakeFetcher({
        path('/v1/me/player/play'): (r) {
          requests.add(r);
          return http.Response('', 204);
        },
      });
      final api = SpotifyApi(f, () async => 'tok');
      await api.play('spotify:playlist:abc', deviceId: 'echo');
      await api.play('spotify:track:def');
      expect(requests, hasLength(2));
      expect(requests[0].headers['content-type'], startsWith('application/json'));
      expect(jsonDecode(requests[0].body), {'context_uri': 'spotify:playlist:abc'});
      expect(requests[1].headers['content-type'], startsWith('application/json'));
      expect(jsonDecode(requests[1].body), {'uris': ['spotify:track:def']});
    });

    test('YouTube oEmbed resolves titles; embed-blocked videos error', () async {
      final f = fakeFetcher({
        (r) => r.url.path == '/oembed' && r.url.queryParameters['url']!.contains('dQw4w9WgXcQ'): (_) => json({'title': 'Baby Shark', 'author_name': 'Pinkfong'}),
        (r) => r.url.path == '/oembed': (_) => http.Response('Unauthorized', 401),
      });
      final info = await YouTubeOEmbed(f).resolve('dQw4w9WgXcQ');
      expect(info.title, 'Baby Shark');
      expect(info.artUrl, contains('dQw4w9WgXcQ'));
      expect(() => YouTubeOEmbed(f).resolve('AAAAAAAAAAA'), throwsA(isA<ProviderException>()));
    });
  });
}
