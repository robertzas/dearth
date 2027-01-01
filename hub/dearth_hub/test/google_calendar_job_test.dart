import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_hub/src/jobs/google_job.dart' show debugGoogleBeforeImport;
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart' show BooleanExpressionOperators, driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

/// An in-memory Google Calendar API: calendars, their sharing, events
/// (series, instance exceptions) and what was asked of it.
class FakeGoogleCalendar {
  final calendars = <String, String>{'primary': 'a@example.com'};
  final acl = <String, List<String>>{};
  final events = <String, Map<String, Map<String, Object?>>>{'primary': {}};
  final writes = <String>[];

  /// Answers instead of the calendar (an error, or no answer at all).
  http.Response? Function(http.Request r)? instead;

  /// Does what was asked, but its answer never gets back.
  bool Function(http.Request r)? loseAnswer;
  var _n = 0;

  Map<String, Object?> put(String cal, Map<String, Object?> e) {
    final id = e['id'] as String? ?? 'e${++_n}';
    return events[cal]![id] = {
      ...e,
      'id': id,
      'status': e['status'] ?? 'confirmed',
      'etag': '"${++_n}"',
      'updated': DateTime.now().toUtc().add(Duration(milliseconds: _n)).toIso8601String(),
    };
  }

  Map<String, Object?>? bySummary(String cal, String summary) => events[cal]!.values.where((e) => e['summary'] == summary).firstOrNull;

  Future<http.Response> handle(http.Request r) async {
    final answer = instead?.call(r) ?? _answer(r);
    if (loseAnswer?.call(r) ?? false) throw http.ClientException('Connection reset', r.url);
    return answer;
  }

  /// A list has no more of a cancelled day than Google promises: its ids and
  /// its original start.
  static Map<String, Object?> _listed(Map<String, Object?> e) => e['status'] == 'cancelled' && e['recurringEventId'] != null
      ? {for (final k in const ['id', 'etag', 'status', 'recurringEventId', 'originalStartTime']) k: ?e[k]}
      : e;

  /// The day an instance's id ends in, as Google writes it.
  static Map<String, Object?> _originalStart(String id) {
    final at = id.substring(id.lastIndexOf('_') + 1);
    return at.contains('T') ? {'dateTime': at} : {'date': '${at.substring(0, 4)}-${at.substring(4, 6)}-${at.substring(6)}'};
  }

  http.Response _answer(http.Request r) {
    final s = [for (final p in r.url.pathSegments) Uri.decodeComponent(p)]; // calendar/v3/…
    http.Response ok(Object body) => http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
    Map<String, Object?> body() => jsonDecode(r.body) as Map<String, Object?>;
    if (s.length == 3 && s[2] == 'calendars' && r.method == 'POST') {
      final id = 'cal${++_n}@group.calendar.google.com';
      calendars[id] = body()['summary']! as String;
      events[id] = {};
      writes.add('calendar ${calendars[id]}');
      return ok({'id': id, 'summary': calendars[id]});
    }
    if (s.length < 5 || s[2] != 'calendars') return http.Response('no route ${r.method} ${r.url}', 599);
    final cal = s[3];
    if (s[4] == 'acl') {
      final b = body();
      acl.putIfAbsent(cal, () => []).add('${(b['scope']! as Map)['value']} ${b['role']}');
      return ok({'id': 'user:x', 'role': b['role']});
    }
    final all = events[cal];
    if (all == null) return http.Response('no calendar', 404);
    if (s.length == 5 && r.method == 'GET') return ok({'items': [for (final e in all.values) _listed(e)], 'nextSyncToken': 'sync${++_n}'});
    if (s.length == 5 && r.method == 'POST') {
      if (all.containsKey(body()['id'])) return http.Response('{"error": {"errors": [{"reason": "duplicate"}], "code": 409}}', 409);
      final e = put(cal, body());
      writes.add('insert ${e['summary']}');
      return ok(e);
    }
    final id = s[5];
    final existing = all[id];
    // An instance of a series: Google knows it before it's an exception.
    final series = existing == null && id.contains('_') ? all[id.substring(0, id.lastIndexOf('_'))] : null;
    if (existing == null && series == null) return http.Response('not found', 404);
    final instance = series == null ? const <String, Object?>{} : {'recurringEventId': series['id'], 'originalStartTime': _originalStart(id)};
    if (r.method == 'GET') return ok(existing!);
    if (s.length == 7 && s[6] == 'move' && r.method == 'POST') {
      // The event and its changed days, under the same ids; what stays behind is cancelled.
      final to = r.url.queryParameters['destination']!;
      for (final e in [for (final e in all.values) if (e['id'] == id || e['recurringEventId'] == id) e]) {
        put(to, e);
        put(cal, {...e, 'status': 'cancelled'});
      }
      writes.add('move ${existing!['summary']}');
      return ok(events[to]![id]!);
    }
    final match = r.headers['If-Match'];
    if (match != null && existing != null && match != existing['etag']) return http.Response('changed', 412);
    if (r.method == 'PATCH') {
      final e = put(cal, {...?existing, ...instance, ...body(), 'id': id});
      // No repeat any more: Google leaves the field out, and the series' days go.
      if (e['recurrence'] case final List<Object?> lines when lines.isEmpty) {
        e.remove('recurrence');
        for (final day in [for (final d in all.values) if (d['recurringEventId'] == id) d]) {
          put(cal, {...day, 'status': 'cancelled'});
        }
      }
      writes.add('patch ${e['summary']}');
      return ok(e);
    }
    if (r.method == 'DELETE') {
      if (existing?['status'] == 'cancelled') return http.Response('gone', 410);
      put(cal, {...?existing, ...instance, 'id': id, 'status': 'cancelled'});
      for (final e in [for (final e in all.values) if (e['recurringEventId'] == id) e]) {
        put(cal, {...e, 'status': 'cancelled'});
      }
      writes.add('cancel $id');
      return http.Response('', 204);
    }
    return http.Response('no route ${r.method} ${r.url}', 599);
  }
}

/// Google Calendar on the Hub, end to end against a fake API: the shared
/// Family calendar (FR-CAL-04), reminders both ways (FR-CAL-20), and wall
/// edits that wait until Google has them (FR-CAL-03).
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late DearthHub hub;
  late Directory dir;
  late FakeGoogleCalendar google;
  const phone = DeviceIdentity(deviceId: 'phone', role: DeviceRole.personal, admin: true);
  final denver = HouseholdTime.named('America/Denver');

  Future<DearthHub> start() => DearthHub.start(
        HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, adminPassword: 'test-admin', jobsEnabled: false),
        listen: false,
        fetcher: Fetcher(client: MockClient(google.handle), maxRetries: 1, sleep: (_) async {}),
      );

  /// What signing in to Google leaves on the Hub.
  Future<void> signIn({Duration expiresIn = const Duration(days: 1), String email = 'a@example.com'}) => hub.context.vault.putJson('${SecretIds.googleAccountPrefix}$email', {
        'email': email,
        'tokens': OAuthTokens(
          accessToken: 'tok',
          refreshToken: 'refresh',
          expiresAtMs: DateTime.now().add(expiresIn).millisecondsSinceEpoch,
          scope: [...GoogleOAuth.calendarScopes, GoogleOAuth.appCalendarsScope, GoogleOAuth.sharingScope].join(' '),
        ).toJson(),
      });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-gcal-test');
    google = FakeGoogleCalendar();
    hub = await start();
    await hub.context.kernel.upsert('households', Ids.household, {'timezone': 'America/Denver'});
    await signIn();
  });

  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  Future<void> round() => hub.context.scheduler.runAndWait('google-calendar');
  Future<Event?> row(String id) => (hub.db.select(hub.db.events)..where((t) => t.id.equals(id))).getSingleOrNull();
  Future<void> fromPhone(String id, Map<String, Object?> fields, {OpKind kind = OpKind.upsert}) async {
    final (_, rejected) = await hub.context.kernel.accept(phone, [hub.context.kernel.mutator.makeOp('events', id, fields, kind: kind)]);
    expect(rejected, isEmpty);
  }

  int at(int day, int h) => denver.msAt(LocalDate(2026, 10, day), h);
  String iso(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String();
  Map<String, Object?>? status() => hub.context.integrations.status['google'];

  /// Alex's Google calendar, with [titles] in it and on the wall (event ids
  /// by title).
  final source = stableId('gcal', ['a@example.com', 'primary']);
  Future<Map<String, String>> alex(List<String> titles) async {
    await hub.context.kernel.upsert('calendar_sources', source, {'kind': 'google', 'account_id': 'a@example.com', 'remote_id': 'primary', 'name': 'Alex', 'writable': true, 'enabled': true});
    final ids = {
      for (final (i, title) in titles.indexed)
        title: RemoteEvent.localId(source, google.put('primary', {'summary': title, 'start': {'dateTime': iso(at(12 + i, 16))}, 'end': {'dateTime': iso(at(12 + i, 17))}})['id']! as String),
    };
    await round();
    google.writes.clear();
    return ids;
  }

  Map<String, Object?> newEvent(String title, int day) =>
      {'source_id': source, 'title': title, 'start_ms': at(day, 9), 'end_ms': at(day, 10), 'tz': 'America/Denver', 'status': 'confirmed', 'deleted': false};
  Future<List<Event>> live() => (hub.db.select(hub.db.events)..where((t) => t.sourceId.equals(source) & t.deleted.equals(false))).get();

  test('SPEC §8.4.4: a sync that finds nothing new writes no op; the times stay on the Hub', () async {
    // The time zone set above asked for the weather: its report is not ours to count.
    await hub.context.scheduler.runAndWait('weather');
    await alex(['Soccer']);
    await round(); // "ok · 1 events" becomes "ok"
    Future<int> ops() async => (await hub.db.select(hub.db.opLog).get()).length;
    Future<Map<String, Object?>> published() async => (await hub.context.integrations.setting('integrations.status'))['google']! as Map<String, Object?>;
    final before = await ops();
    final ran = status()!['lastRunMs']! as int;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await round();
    await round();
    expect(await ops(), before);
    expect(status()!['lastRunMs'], greaterThan(ran), reason: 'the health page still says when it ran');
    expect((await published()).keys, isNot(contains('lastRunMs')));

    // Trouble, and its end, go out once each.
    google.instead = (_) => http.Response('{"error": {"message": "backend"}}', 500);
    await round();
    expect((await published())['ok'], isFalse);
    final broken = await ops();
    expect(broken, before + 2, reason: 'the calendar’s status and the report');
    await round();
    expect(await ops(), broken);
    google.instead = null;
    await round();
    expect((await published())['ok'], isTrue);
    expect(await ops(), broken + 2);
  });

  test('FR-CAL-04: the Family calendar is made in Google, shared, made the default, and takes the Hub’s events along', () async {
    final k = hub.context.kernel;
    await k.upsert('calendar_sources', Ids.familyCalendar, {'kind': 'local', 'name': 'Family', 'writable': true, 'is_default': true, 'enabled': true});
    await hub.context.integrations.putSetting(SettingKeys.calendarReminders, {Ids.familyCalendar: [15]});
    Map<String, Object?> ev(String title, int start, {String? rrule, String reminders = '[15]'}) =>
        {'source_id': Ids.familyCalendar, 'title': title, 'start_ms': start, 'end_ms': start + 3600000, 'tz': 'America/Denver', 'rrule': rrule, 'reminders': reminders, 'status': 'confirmed'};
    await k.upsert('events', 'dentist', ev('Dentist', at(14, 15)));
    await k.upsert('events', 'swim', ev('Swim', at(10, 17), rrule: 'FREQ=WEEKLY;COUNT=4'));
    // "This event" edits on the wall: one Swim moved later, one skipped.
    await k.upsert('events', 'swim-late', {...ev('Swim (late)', at(17, 18)), 'recurring_parent_id': 'swim', 'original_start_ms': at(17, 17)});
    await k.upsert('events', 'swim-off', {...ev('Swim', at(24, 17)), 'recurring_parent_id': 'swim', 'original_start_ms': at(24, 17), 'status': 'cancelled'});
    await k.upsert('events', 'trip', {
      'source_id': Ids.familyCalendar, 'title': 'Trip', 'all_day': true, 'start_date': '2026-10-20', 'end_date': '2026-10-22', //
      'start_ms': denver.startOfDayMs(const LocalDate(2026, 10, 20)), 'end_ms': denver.startOfDayMs(const LocalDate(2026, 10, 22)), 'reminders': '[0,840]',
    });

    final made = await hub.context.google.createFamilyCalendar(account: 'a@example.com', share: ['B@example.com', 'a@example.com'], move: true);
    expect(made['shared'], ['b@example.com'], reason: 'not with the account that owns it');
    expect(made['moved'], 5);
    await round();

    final cal = google.calendars.entries.singleWhere((e) => e.value == 'Family').key;
    expect(google.acl[cal], ['b@example.com writer']);
    final source = made['source']! as String;
    final sources = {for (final s in await hub.db.select(hub.db.calendarSources).get()) s.id: s};
    expect((sources[source]!.remoteId, sources[source]!.isDefault, sources[source]!.enabled), (cal, true, true));
    expect((sources[Ids.familyCalendar]!.isDefault, sources[Ids.familyCalendar]!.enabled), (false, false), reason: 'the Hub’s own Family steps aside');
    expect((await hub.context.integrations.setting(SettingKeys.calendarGoogleFamily))['source'], source);
    expect((await hub.context.integrations.setting(SettingKeys.calendarReminders))[source], [15], reason: 'new events keep starting with its reminders');

    // Up in Google: the one-off, the series, its moved and skipped instances.
    final dentist = google.bySummary(cal, 'Dentist')!;
    expect(dentist['reminders'], {'useDefault': false, 'overrides': [{'method': 'popup', 'minutes': 15}]});
    final swim = google.bySummary(cal, 'Swim')!;
    expect(swim['recurrence'], ['RRULE:FREQ=WEEKLY;COUNT=4']);
    final late = google.events[cal]!['${swim['id']}_20261017T230000Z']!;
    expect((late['summary'], late['recurringEventId']), ('Swim (late)', swim['id']));
    expect(google.events[cal]!['${swim['id']}_20261024T230000Z']!['status'], 'cancelled');
    expect(google.bySummary(cal, 'Trip')!['reminders'], {'useDefault': false, 'overrides': [{'method': 'popup', 'minutes': 360}]}, reason: '"Morning of" has no Google form');

    // Back down: the same rows, now with remote ids; nothing doubled or dropped.
    final rows = await (hub.db.select(hub.db.events)..where((t) => t.sourceId.equals(source))).get();
    expect(rows.map((e) => (e.id, e.deleted)).toSet(), {('dentist', false), ('swim', false), ('swim-late', false), ('swim-off', false), ('trip', false)});
    expect(rows.every((e) => e.remoteId != null), isTrue);
    expect(decodeReminders((await row('trip'))!.reminders), [0, 840], reason: 'the wall keeps its morning reminder');

    // Asking again doesn't make a second calendar.
    google.writes.clear();
    expect((await hub.context.google.createFamilyCalendar(account: 'a@example.com'))['source'], source);
    expect(google.writes, isEmpty);
  });

  test('FR-CAL-20: reminders come down from Google and go back up without losing a parent’s own', () async {
    final k = hub.context.kernel;
    await k.upsert('calendar_sources', source, {'kind': 'google', 'account_id': 'a@example.com', 'remote_id': 'primary', 'name': 'Alex', 'writable': true, 'enabled': true});
    final practice = google.put('primary', {
      'summary': 'Practice', 'start': {'dateTime': iso(at(12, 16))}, 'end': {'dateTime': iso(at(12, 17))}, 'reminders': {'useDefault': true}, //
    });
    final dinner = google.put('primary', {
      'summary': 'Dinner', 'start': {'dateTime': iso(at(13, 18))}, 'end': {'dateTime': iso(at(13, 19))},
      'reminders': {'useDefault': false, 'overrides': [{'method': 'popup', 'minutes': 10}, {'method': 'email', 'minutes': 60}]},
    });
    await round();
    final practiceId = RemoteEvent.localId(source, practice['id']! as String), dinnerId = RemoteEvent.localId(source, dinner['id']! as String);
    expect((await row(practiceId))!.reminders, kCalendarReminders, reason: 'follows the calendar: quiet on the wall until the family sets a default');
    expect(decodeReminders((await row(dinnerId))!.reminders), [10]);

    // A title edit on the wall leaves Google's reminders as they were.
    google.writes.clear();
    await fromPhone(practiceId, {'title': 'Soccer practice'});
    await round();
    expect(google.writes, ['patch Soccer practice']);
    expect(google.events['primary']![practice['id']]!['reminders'], {'useDefault': true});

    // New reminders from the wall replace the popups and keep the email.
    await fromPhone(dinnerId, {'reminders': '[30,60]'});
    await round();
    expect(google.events['primary']![dinner['id']]!['reminders'], {
      'useDefault': false,
      'overrides': [{'method': 'popup', 'minutes': 30}, {'method': 'popup', 'minutes': 60}, {'method': 'email', 'minutes': 60}],
    });
    expect(decodeReminders((await row(dinnerId))!.reminders), [30, 60]);

    // On a phone, Google: back to the default.
    google.put('primary', {...google.events['primary']![dinner['id']]!, 'reminders': {'useDefault': true}});
    await round();
    expect((await row(dinnerId))!.reminders, kCalendarReminders);
  });

  test('FR-CAL-03: a wall edit survives the Hub stopping before it reaches Google', () async {
    final ids = await alex(['Practice', 'Dinner', 'Piano']);
    await fromPhone(ids['Practice']!, {'title': 'Soccer practice'});
    await fromPhone(ids['Dinner']!, const {}, kind: OpKind.delete);
    await fromPhone('party', newEvent('Party', 20));
    await hub.stop();
    expect(google.writes, isEmpty);

    hub = await start();
    await round();
    expect(google.writes, unorderedEquals(['patch Soccer practice', startsWith('cancel '), 'insert Party']));
    expect((await live()).map((e) => e.title), unorderedEquals(['Soccer practice', 'Piano', 'Party']));
    expect((await row('party'))!.remoteId, isNotNull);
    expect((status()!['ok'], status()!['waiting']), (true, 0));

    // Once is enough, through another restart too.
    google.writes.clear();
    await round();
    await hub.stop();
    hub = await start();
    await round();
    expect(google.writes, isEmpty);
  });

  test('FR-CAL-03: wall edits wait out hours without internet, and Settings can say how many', () async {
    final ids = await alex(['Practice', 'Dinner']);
    google.instead = (r) => throw http.ClientException('Network is unreachable', r.url);
    await fromPhone(ids['Practice']!, {'title': 'Soccer practice'});
    await fromPhone('party', newEvent('Party', 20));
    await round();
    final job = hub.context.google;
    expect(job.nextDelay(), const Duration(minutes: 1), reason: 'a short drop is over soon');
    var out = Duration.zero;
    while (out < const Duration(hours: 3)) {
      out += job.nextDelay();
      await round();
    }
    expect(job.nextDelay(), const Duration(minutes: 10));
    await hub.stop(); // an update in the middle of it
    hub = await start();
    await fromPhone(ids['Dinner']!, {'title': 'Dinner at Bea’s'});
    await round();
    expect(status(), allOf(containsPair('ok', false), containsPair('waiting', 3), containsPair('waitingFor', 'Google can’t be reached'), containsPair('refused', isEmpty)));
    expect((await row(ids['Practice']!))!.title, 'Soccer practice');

    google.instead = null;
    await round();
    expect(google.writes, unorderedEquals(['patch Soccer practice', 'insert Party', 'patch Dinner at Bea’s']));
    expect((status()!['ok'], status()!['waiting']), (true, 0));
    expect(hub.context.google.nextDelay(), const Duration(minutes: 10));
  });

  test('FR-CAL-03: wall edits wait for the family to sign in to Google again', () async {
    final ids = await alex(['Practice']);
    await hub.context.vault.putJson(SecretIds.googleClient, {'clientId': 'c', 'clientSecret': 's'});
    await signIn(expiresIn: Duration.zero);
    google.instead = (r) => r.url.host == 'oauth2.googleapis.com' ? http.Response('{"error": "invalid_grant"}', 400) : null;
    await fromPhone(ids['Practice']!, {'title': 'Soccer practice'});
    await round();
    await round();
    expect(status(), allOf(containsPair('ok', false), containsPair('waiting', 1), containsPair('waitingFor', 'Reconnect Google (a@example.com)'), containsPair('refused', isEmpty)));

    // A token Google stopped taking early reads the same.
    await signIn();
    google.instead = (r) => http.Response('{"error": {"code": 401}}', 401);
    await round();
    expect(status(), allOf(containsPair('waiting', 1), containsPair('waitingFor', 'Reconnect Google (a@example.com)')));

    google.instead = null;
    await signIn();
    await round();
    expect(google.writes, ['patch Soccer practice']);
    expect((status()!['ok'], status()!['waiting']), (true, 0));
  });

  test('FR-CAL-03: an event Google refuses is named, and one it chokes on doesn’t hold up the others', () async {
    final ids = await alex(['Practice', 'Dinner', 'Piano']);
    google.instead = (r) => switch (r.method == 'PATCH' ? (jsonDecode(r.body) as Map)['summary'] : null) {
          'Backwards' => http.Response('{"error": {"errors": [{"reason": "timeRangeEmpty"}], "code": 400}}', 400),
          'Choke' => http.Response('Backend Error', 503),
          'Quota' => http.Response('{"error": {"errors": [{"reason": "quotaExceeded"}], "code": 403}}', 403),
          _ => null,
        };
    await fromPhone(ids['Practice']!, {'title': 'Backwards'});
    await fromPhone(ids['Dinner']!, {'title': 'Choke'});
    await fromPhone(ids['Piano']!, {'title': 'Piano recital'});
    await round();
    await round();
    expect(google.writes, ['patch Piano recital']);
    expect(status(), allOf(containsPair('waiting', 1), containsPair('waitingFor', contains('503'))));
    final refused = {'id': ids['Practice'], 'title': 'Backwards', 'calendar': 'Alex', 'source': source, 'reason': 'it doesn’t accept the event as it is'};
    expect(status()!['refused'], [refused]);
    await fromPhone(ids['Dinner']!, {'title': 'Quota'});
    await round();
    expect(status(), allOf(containsPair('waiting', 1), containsPair('refused', [refused])), reason: 'a quota passes; a refusal is still there to read');

    // Edited on the wall, both go.
    google.writes.clear();
    await fromPhone(ids['Practice']!, {'title': 'Practice at 5'});
    await fromPhone(ids['Dinner']!, {'title': 'Dinner at 6'});
    await round();
    expect(google.writes, unorderedEquals(['patch Practice at 5', 'patch Dinner at 6']));
    expect(status(), allOf(containsPair('ok', true), containsPair('waiting', 0), containsPair('refused', isEmpty)));
  });

  test('FR-CAL-03: a new event whose answer got lost is in both calendars once', () async {
    await alex(const []);
    google.loseAnswer = (r) => r.method == 'POST' && r.url.path.endsWith('/events');
    await fromPhone('party', newEvent('Party', 20));
    await round();
    expect(google.writes, ['insert Party']);
    expect((await live()).map((e) => e.id), ['party'], reason: 'Google lists it already, under an id the row doesn’t know yet');
    google.loseAnswer = null;
    await round();
    expect(google.events['primary']!.values.map((e) => e['summary']), ['Party']);
    final party = (await live()).single;
    expect((party.id, party.remoteId), ('party', google.events['primary']!.keys.single));

    // Deleted before the Hub knew it had arrived.
    google.loseAnswer = (r) => r.method == 'POST' && r.url.path.endsWith('/events');
    await fromPhone('picnic', newEvent('Picnic', 21));
    await round();
    google.loseAnswer = null;
    await fromPhone('picnic', const {}, kind: OpKind.delete);
    await round();
    expect(google.bySummary('primary', 'Picnic')!['status'], 'cancelled');
    expect((await live()).map((e) => e.id), ['party']);
  });

  test('SPEC §13.2: deletes follow the last change, and a conflict doesn’t stop the rest', () async {
    final ids = await alex(['Practice', 'Dinner', 'Piano']);
    Map<String, Object?> inGoogle(String was) => google.events['primary']!.values.singleWhere((e) => RemoteEvent.localId(source, e['id']! as String) == ids[was]);
    // Google's clock in the fake runs a few ms ahead.
    Future<void> later() => Future<void>.delayed(const Duration(milliseconds: 100));

    // Deleted on the wall, then changed on a phone: it stays, as changed.
    await fromPhone(ids['Practice']!, const {}, kind: OpKind.delete);
    await later();
    google.put('primary', {...inGoogle('Practice'), 'summary': 'Practice moved'});
    // Changed on a phone, then deleted on the wall: it goes.
    google.put('primary', {...inGoogle('Dinner'), 'summary': 'Dinner moved'});
    await later();
    await fromPhone(ids['Dinner']!, const {}, kind: OpKind.delete);
    await fromPhone(ids['Piano']!, {'title': 'Piano recital'});
    await round();
    expect((await live()).map((e) => e.title), unorderedEquals(['Practice moved', 'Piano recital']));
    expect((inGoogle('Practice')['status'], inGoogle('Dinner')['status']), ('confirmed', 'cancelled'));
    expect(google.writes, contains('patch Piano recital'));

    // Undone on the wall after Google had the delete: it comes back.
    await later();
    await fromPhone(ids['Dinner']!, {'deleted': false});
    await round();
    expect(inGoogle('Dinner')['status'], 'confirmed');
    expect((await live()).map((e) => e.id), contains(ids['Dinner']));
  });

  test('SPEC §13.2: a full resync leaves an event alone while its edit waits', () async {
    final ids = await alex(['Practice', 'Dinner']);
    google.instead = (r) {
      if (r.url.queryParameters.containsKey('syncToken')) return http.Response('full sync required', 410);
      return r.method == 'PATCH' ? http.Response('Backend Error', 503) : null;
    };
    await fromPhone(ids['Practice']!, {'title': 'Soccer practice'});
    await round();
    expect((await live()).map((e) => e.title), unorderedEquals(['Soccer practice', 'Dinner']));
    google.instead = null;
    await round();
    expect(google.writes, ['patch Soccer practice']);
    expect((await live()).map((e) => e.title), unorderedEquals(['Soccer practice', 'Dinner']));
  });

  // ── An event given another calendar on the wall (SPEC §13.2) ──────────────

  /// A second calendar next to Alex's: Sam's (another account), Alex's own
  /// work calendar, or one that isn't Google's.
  Future<String> second({String account = 'b@example.com', String remote = 'sam', bool local = false}) async {
    final id = local ? 'local-cal' : stableId('gcal', [account, remote]);
    if (!local) {
      google.calendars[remote] = account;
      google.events[remote] = {};
      if (account != 'a@example.com') await signIn(email: account);
    }
    await hub.context.kernel.upsert('calendar_sources', id, {
      'kind': local ? 'local' : 'google', 'account_id': local ? null : account, 'remote_id': local ? null : remote, //
      'name': 'Second', 'writable': true, 'enabled': true,
    });
    return id;
  }

  /// What the wall shows: title and calendar of each event and changed day.
  Future<List<(String, String)>> wall() async =>
      [for (final e in await hub.db.select(hub.db.events).get()) if (!e.deleted && e.status != 'cancelled') (e.title, e.sourceId)];

  /// What people see in Google: the events of [cal] that aren't cancelled.
  Iterable<Object?> shown(String cal) => google.events[cal]!.values.where((e) => e['status'] != 'cancelled').map((e) => e['summary']);

  /// Syncs until nothing waits, from the start too, and checks nothing goes up twice.
  Future<void> settle() async {
    await round();
    expect(status(), allOf(containsPair('ok', true), containsPair('waiting', 0), containsPair('refused', isEmpty)));
    final sent = [...google.writes];
    await round();
    google.instead = (r) => r.url.queryParameters.containsKey('syncToken') ? http.Response('full sync required', 410) : null;
    await round();
    google.instead = null;
    expect(google.writes, sent, reason: 'once is enough');
  }

  test('SPEC §13.2: an event moved to another account’s calendar leaves the old one, whoever made it', () async {
    final ids = await alex(['Practice']);
    await fromPhone('party', newEvent('Party', 20));
    await round();
    google.writes.clear();
    final sam = await second();
    await fromPhone(ids['Practice']!, {'source_id': sam, 'title': 'Soccer practice'});
    await fromPhone('party', {'source_id': sam});
    await settle();
    expect(google.writes, unorderedEquals([startsWith('cancel '), startsWith('cancel '), 'insert Soccer practice', 'insert Party']));
    expect(shown('primary'), isEmpty);
    expect(shown('sam'), unorderedEquals(['Soccer practice', 'Party']));
    expect(await wall(), unorderedEquals([('Soccer practice', sam), ('Party', sam)]));

    // It is Sam's now: edits and deletes go there. And back again.
    google.writes.clear();
    await fromPhone('party', {'title': 'Birthday party'});
    await fromPhone(ids['Practice']!, {'source_id': source});
    await settle();
    expect(google.writes, unorderedEquals(['patch Birthday party', startsWith('cancel '), 'insert Soccer practice']));
    expect((shown('primary').single, shown('sam').single), ('Soccer practice', 'Birthday party'));
    expect(await wall(), unorderedEquals([('Soccer practice', source), ('Birthday party', sam)]));
  });

  test('SPEC §13.2: a move waits for either account, and a change on a phone comes along', () async {
    final ids = await alex(['Practice', 'Dinner']);
    final sam = await second();
    final practice = google.bySummary('primary', 'Practice')!;
    google.instead = (r) => r.url.path.contains('/primary/') && r.method == 'DELETE' ? http.Response('Backend Error', 503) : null;
    await fromPhone(ids['Practice']!, {'source_id': sam});
    google.put('primary', {...practice, 'summary': 'Practice, field 2'});
    await round();
    expect(status(), containsPair('waiting', 1));
    expect(await wall(), unorderedEquals([('Practice', sam), ('Dinner', source)]), reason: 'the old copy, still in Google, makes no second event');

    // Out of Alex's, but Sam's can't be reached.
    google.instead = (r) => r.url.path.contains('/sam/') ? http.Response('Backend Error', 503) : null;
    await hub.stop();
    hub = await start();
    await round();
    expect(status(), containsPair('waiting', 1));
    expect(shown('primary'), ['Dinner']);
    google.instead = null;
    await settle();
    expect(shown('sam'), ['Practice, field 2']);
    expect(await wall(), unorderedEquals([('Practice, field 2', sam), ('Dinner', source)]));

    // Moved, then deleted before the Hub got to it.
    await fromPhone(ids['Dinner']!, {'source_id': sam});
    await fromPhone(ids['Dinner']!, const {}, kind: OpKind.delete);
    await settle();
    expect(shown('primary'), isEmpty);
    expect(shown('sam'), ['Practice, field 2']);
  });

  test('SPEC §13.2: within one account Google moves the event, guests and all', () async {
    final ids = await alex(['Practice', 'Invited']);
    final work = await second(account: 'a@example.com', remote: 'work');
    final practice = google.put('primary', {...google.bySummary('primary', 'Practice')!, 'attendees': [{'email': 'coach@example.com'}]});
    await round();
    google.writes.clear();

    // The move arrives, but its answer doesn't.
    google.loseAnswer = (r) => r.url.path.endsWith('/move');
    await fromPhone(ids['Practice']!, {'source_id': work, 'title': 'Soccer practice'});
    await round();
    expect(status(), containsPair('waiting', 1));
    google.loseAnswer = null;
    await settle();
    expect(google.writes, ['move Practice', 'patch Soccer practice']);
    final now = google.events['work']![practice['id']]!;
    expect(now, allOf(containsPair('summary', 'Soccer practice'), containsPair('attendees', [{'email': 'coach@example.com'}])));
    expect(shown('primary'), ['Invited']);
    expect(await wall(), unorderedEquals([('Soccer practice', work), ('Invited', source)]));

    // Someone else's event can't change its organizer: a copy takes its place.
    google.writes.clear();
    google.instead = (r) => r.url.path.endsWith('/move') ? http.Response('{"error": {"errors": [{"reason": "cannotChangeOrganizer"}], "code": 400}}', 400) : null;
    await fromPhone(ids['Invited']!, {'source_id': work});
    await settle();
    expect(google.writes, [startsWith('cancel '), 'insert Invited']);
    expect(shown('work'), unorderedEquals(['Soccer practice', 'Invited']));
  });

  test('SPEC §13.2: an event moved to a calendar that isn’t Google’s leaves Google', () async {
    final ids = await alex(['Practice', 'Dinner']);
    final local = await second(local: true);
    await fromPhone(ids['Practice']!, {'source_id': local});
    await settle();
    expect(google.writes, [startsWith('cancel ')]);
    expect(shown('primary'), ['Dinner']);
    expect(await wall(), unorderedEquals([('Practice', local), ('Dinner', source)]));
    expect((await row(ids['Practice']!))!.remoteId, isNull);
  });

  /// Alex's weekly Swim from Google: the 17th later (by a phone), the 24th
  /// skipped and the 31st renamed on the wall.
  Future<String> swim() async {
    await alex(const []);
    final series = google.put('primary', {
      'summary': 'Swim', 'recurrence': ['RRULE:FREQ=WEEKLY;COUNT=4'], //
      'start': {'dateTime': iso(at(10, 17)), 'timeZone': 'America/Denver'}, 'end': {'dateTime': iso(at(10, 18)), 'timeZone': 'America/Denver'},
    });
    google.put('primary', {
      'id': '${series['id']}_20261017T230000Z', 'recurringEventId': series['id'], 'originalStartTime': {'dateTime': iso(at(17, 17))}, 'summary': 'Swim (late)', //
      'start': {'dateTime': iso(at(17, 18)), 'timeZone': 'America/Denver'}, 'end': {'dateTime': iso(at(17, 19)), 'timeZone': 'America/Denver'},
    });
    await round();
    final id = RemoteEvent.localId(source, series['id']! as String);
    await fromPhone('swim-off', {...newEvent('Swim', 24), 'start_ms': at(24, 17), 'recurring_parent_id': id, 'original_start_ms': at(24, 17), 'status': 'cancelled'});
    await fromPhone('swim-gala', {...newEvent('Gala', 31), 'start_ms': at(31, 17), 'end_ms': at(31, 18), 'recurring_parent_id': id, 'original_start_ms': at(31, 17)});
    await round();
    expect(shown('primary'), unorderedEquals(['Swim', 'Swim (late)', 'Gala']));
    google.writes.clear();
    return id;
  }

  /// The days Swim is on, on the wall.
  Future<List<String>> swims() async => [
        for (final o in RecurrenceExpander(denver).expand(await hub.db.select(hub.db.events).get(), fromMs: at(1, 0), toMs: at(31, 23)))
          '${denver.dateOfMs(o.startMs).day} ${o.event.title}',
      ];

  for (final (where, account) in [('another account', 'b@example.com'), ('the same account', 'a@example.com')]) {
    // A display from before the days went along sends the series only.
    for (final alone in [true, false]) {
      test('SPEC §13.2: a series moved to $where keeps its changed days${alone ? ', when only the series was sent' : ''}', () async {
        final id = await swim();
        final to = await second(account: account, remote: 'to');
        await fromPhone(id, {'source_id': to});
        if (!alone) {
          for (final d in await (hub.db.select(hub.db.events)..where((t) => t.recurringParentId.equals(id))).get()) {
            await fromPhone(d.id, {'source_id': to});
          }
        }
        await settle();
        expect(shown('primary'), isEmpty);
        expect(shown('to'), unorderedEquals(['Swim', 'Swim (late)', 'Gala']));
        final series = google.bySummary('to', 'Swim')!['id'];
        expect(google.events['to']!['${series}_20261024T230000Z']!['status'], 'cancelled');
        expect(await swims(), ['10 Swim', '17 Swim (late)', '31 Gala']);
        expect(await wall(), unorderedEquals([('Swim', to), ('Swim (late)', to), ('Gala', to)]));

        // The days are still the series': an edit reaches them there.
        google.writes.clear();
        await fromPhone('swim-gala', {'title': 'Swim gala'});
        await settle();
        expect(google.writes, ['patch Swim gala']);
        expect(google.events['to']!['${series}_20261031T230000Z']!['summary'], 'Swim gala');
      });
    }
  }

  test('SPEC §13.2: one day of a series given another calendar leaves the series', () async {
    final id = await swim();
    final sam = await second();
    final local = await second(local: true);
    await fromPhone('swim-gala', {'source_id': sam});
    // A day nobody had changed yet, to a calendar that isn't Google's.
    await fromPhone('swim-first', {...newEvent('Pool party', 10), 'source_id': local, 'start_ms': at(10, 17), 'end_ms': at(10, 18), 'recurring_parent_id': id, 'original_start_ms': at(10, 17)});
    await settle();
    expect(shown('primary'), unorderedEquals(['Swim', 'Swim (late)']));
    final series = google.bySummary('primary', 'Swim')!['id'];
    expect([for (final day in [10, 24, 31]) google.events['primary']!['${series}_202610${day}T230000Z']!['status']], everyElement('cancelled'));
    expect(shown('sam'), ['Gala']);
    expect(await swims(), ['10 Pool party', '17 Swim (late)', '31 Gala']);
    expect(await wall(), unorderedEquals([('Swim', source), ('Swim (late)', source), ('Gala', sam), ('Pool party', local)]));
  });

  test('SPEC §13.2: the deleted days of a series made or moved on the wall reach Google', () async {
    await alex(const []);
    // "This and following": the new part is a new series, with the days deleted from the old one.
    await fromPhone('late', {...newEvent('Late swim', 13), 'rrule': 'FREQ=WEEKLY', 'exdates': [at(20, 9)]});
    await fromPhone('trash', {
      ...newEvent('Trash', 13), 'rrule': 'FREQ=WEEKLY', 'all_day': true, 'start_date': '2026-10-13', 'end_date': '2026-10-14', //
      'start_ms': at(13, 0), 'end_ms': at(14, 0), 'exdates': [at(20, 0)],
    });
    await round();
    Object? skipped(String title) => (google.bySummary('primary', title)!['recurrence']! as List).last;
    expect(skipped('Late swim'), 'EXDATE:20261020T150000Z');
    expect(skipped('Trash'), 'EXDATE;VALUE=DATE:20261020');

    await fromPhone('late', {'start_ms': at(13, 10), 'end_ms': at(13, 11), 'exdates': [at(20, 10)]});
    await round();
    await round();
    expect(skipped('Late swim'), 'EXDATE:20261020T160000Z');
    expect(((await row('late'))!.exdates, (await row('trash'))!.exdates), ('[${at(20, 10)}]', '[${at(20, 0)}]'));
  });

  test('SPEC §13.2: the changed days of a series go along to its new part in Google', () async {
    final id = await swim();
    // "This and following" from the 17th on, an hour later: the days come before
    // their new series here, and the Hub still has to send that first.
    Map<String, Object?> day(String title, int day, int h) =>
        {...newEvent(title, day), 'start_ms': at(day, h), 'end_ms': at(day, h + 1), 'recurring_parent_id': 'late', 'original_start_ms': at(day, 18)};
    await fromPhone('late-17', day('Relay', 17, 18));
    await fromPhone('late-31', day('Gala', 31, 17));
    await fromPhone('late', {...newEvent('Swim', 17), 'start_ms': at(17, 18), 'end_ms': at(17, 19), 'rrule': 'FREQ=WEEKLY;COUNT=3', 'exdates': [at(24, 18)]});
    await fromPhone(id, {'rrule': 'FREQ=WEEKLY;UNTIL=20261017T225959Z'});
    for (final d in await (hub.db.select(hub.db.events)..where((t) => t.recurringParentId.equals(id))).get()) {
      await fromPhone(d.id, const {}, kind: OpKind.delete);
    }
    await settle();
    final late = (await row('late'))!.remoteId;
    Map<String, Object?> inGoogle(String at) => google.events['primary']!['${late}_$at']!;
    expect((inGoogle('20261018T000000Z')['summary'], inGoogle('20261101T000000Z')['summary']), ('Relay', 'Gala'));
    expect((inGoogle('20261101T000000Z')['start']! as Map)['dateTime'], iso(at(31, 17)));
    expect(shown('primary'), unorderedEquals(['Swim', 'Swim', 'Relay', 'Gala']));
    expect(await swims(), ['10 Swim', '17 Relay', '31 Gala']);
  });

  test('SPEC §13.2: the changed days of a series moved by a week stay changed in Google', () async {
    final id = await swim();
    final series = google.bySummary('primary', 'Swim')!['id'];
    Map<String, Object?> inGoogle(int day) => google.events['primary']!['${series}_202610${day}T230000Z']!;
    // "All events": the 17th's change is the 24th's now and takes over the row
    // the 24th had, the 31st's leaves October, and the 24th's delete is the 31st's.
    final late = (await (hub.db.select(hub.db.events)..where((t) => t.title.equals('Swim (late)'))).getSingle()).id;
    await fromPhone(id, {'start_ms': at(17, 17), 'end_ms': at(17, 18), 'rrule': 'FREQ=WEEKLY;COUNT=3', 'exdates': [at(31, 17)]});
    await fromPhone(late, const {}, kind: OpKind.delete);
    await fromPhone('swim-gala', const {}, kind: OpKind.delete);
    await fromPhone('swim-off', {...newEvent('Swim (late)', 24), 'start_ms': at(24, 18), 'end_ms': at(24, 19), 'recurring_parent_id': id, 'original_start_ms': at(24, 17)});
    await settle();
    expect((inGoogle(17)['status'], inGoogle(17)['summary']), ('confirmed', 'Swim'));
    expect((inGoogle(24)['status'], inGoogle(24)['summary']), ('confirmed', 'Swim (late)'));
    expect(inGoogle(31)['status'], 'cancelled');
    expect(await swims(), ['17 Swim', '24 Swim (late)']);
  });

  test('SPEC §13.2: Undo gives a day of a series back in Google, moved or deleted', () async {
    final id = await swim();
    final series = google.events['primary']!.values.singleWhere((e) => e['summary'] == 'Swim');
    google.put('primary', {...series, 'location': 'Pool', 'reminders': {'useDefault': false, 'overrides': [{'method': 'popup', 'minutes': 30}, {'method': 'email', 'minutes': 60}]}});
    await fromPhone(id, {'profile_ids': ['kid'], 'icon': '🏊'});
    await round();
    Map<String, Object?> inGoogle(int day) => google.events['primary']!['${series['id']}_202610${day}T230000Z']!;

    // The 10th dragged two hours later.
    await fromPhone('swim-drag', {...newEvent('Swim', 10), 'start_ms': at(10, 19), 'end_ms': at(10, 20), 'recurring_parent_id': id, 'original_start_ms': at(10, 17)});
    await settle();
    expect((inGoogle(10)['start']! as Map)['dateTime'], iso(at(10, 19)));

    // Undo, there and for the 24th's delete.
    google.writes.clear();
    await fromPhone('swim-drag', const {}, kind: OpKind.delete);
    await fromPhone('swim-off', {'deleted': true});
    await settle();
    expect(google.writes, ['patch Swim', 'patch Swim']);
    for (final day in [10, 24]) {
      expect(inGoogle(day), allOf(containsPair('status', 'confirmed'), containsPair('summary', 'Swim'), containsPair('location', 'Pool')));
      expect((inGoogle(day)['start']! as Map)['dateTime'], iso(at(day, 17)));
      expect((inGoogle(day)['end']! as Map)['dateTime'], iso(at(day, 18)));
      expect((inGoogle(day)['reminders']! as Map)['overrides'], [{'method': 'popup', 'minutes': 30}, {'method': 'email', 'minutes': 60}]);
    }
    expect(await swims(), ['10 Swim', '17 Swim (late)', '24 Swim', '31 Gala']);
    for (final day in ['swim-drag', 'swim-off']) {
      final e = (await row(day))!;
      expect((e.profileIds, e.icon, e.startMs), ('["kid"]', '🏊', e.originalStartMs));
    }
  });

  test('SPEC §13.2: "Never repeats" on the wall takes the repeat away in Google, and it stays away', () async {
    final id = await swim();
    final series = google.bySummary('primary', 'Swim')!['id']! as String;
    Map<String, Object?> inGoogle() => google.events['primary']![series]!;

    // A title alone says nothing about the repeat.
    await fromPhone(id, {'title': 'Swim club'});
    await round();
    expect(inGoogle()['recurrence'], ['RRULE:FREQ=WEEKLY;COUNT=4']);

    // The Hub stops before Google has it.
    await fromPhone(id, {'title': 'Swim', 'rrule': null});
    google.instead = (_) => http.Response('{"error": {"message": "backend"}}', 500);
    await round();
    google.instead = null;
    await hub.stop();
    hub = await start();
    await settle();
    expect(inGoogle(), isNot(contains('recurrence')));
    expect(shown('primary'), ['Swim']);
    expect(await swims(), ['10 Swim']);

    // The next change made in Google used to bring it back.
    google.put('primary', {...inGoogle(), 'summary': 'Swim test'});
    await round();
    expect(await swims(), ['10 Swim test']);
    expect((await row(id))!.rrule, isNull);
  });

  test('SPEC §13.2: Undo of a repeat just added reaches Google', () async {
    final id = (await alex(['Piano']))['Piano']!;
    await fromPhone(id, {'rrule': 'FREQ=WEEKLY'});
    await round();
    expect(google.bySummary('primary', 'Piano')!['recurrence'], ['RRULE:FREQ=WEEKLY']);
    await fromPhone(id, {'rrule': null});
    await round();
    expect(google.bySummary('primary', 'Piano'), isNot(contains('recurrence')));

    // On an event made here, whose insert arrived without its answer.
    google.loseAnswer = (r) => r.method == 'POST';
    await fromPhone('party', {...newEvent('Party', 20), 'rrule': 'FREQ=WEEKLY'});
    await round();
    google.loseAnswer = null;
    expect(google.bySummary('primary', 'Party')!['recurrence'], ['RRULE:FREQ=WEEKLY']);
    await fromPhone('party', {'rrule': null});
    await settle();
    expect(google.bySummary('primary', 'Party'), isNot(contains('recurrence')));
  });

  test('SPEC §13.2: a series of single dates, which the wall shows without a rule, keeps them', () async {
    await alex(const []);
    final dates = ['RDATE;TZID=America/Denver:20261014T170000,20261022T170000'];
    final e = google.put('primary', {
      'summary': 'Clinic', 'recurrence': dates, //
      'start': {'dateTime': iso(at(10, 17)), 'timeZone': 'America/Denver'}, 'end': {'dateTime': iso(at(10, 18)), 'timeZone': 'America/Denver'},
    });
    await round();
    // What the editor writes for a new title.
    await fromPhone(RemoteEvent.localId(source, e['id']! as String), {'title': 'Eye clinic', 'rrule': null, 'reminders': '[30]'});
    await round();
    expect(google.bySummary('primary', 'Eye clinic')!['recurrence'], dates);
  });

  test('SPEC §13.2: Undo gives an all-day day of a series back, with its reminders', () async {
    await alex(const []);
    final series = google.put('primary', {'summary': 'Trash', 'recurrence': ['RRULE:FREQ=WEEKLY'], 'start': {'date': '2026-10-06'}, 'end': {'date': '2026-10-07'}})['id']! as String;
    await round();
    final id = RemoteEvent.localId(source, series);
    await fromPhone(id, {'reminders': [0, 720]}); // "Morning of" stays on the wall
    final day = {...newEvent('Trash', 14), 'all_day': true, 'start_date': '2026-10-14', 'end_date': '2026-10-15', 'start_ms': at(14, 0), 'end_ms': at(15, 0)};
    await fromPhone('trash-late', {...day, 'recurring_parent_id': id, 'original_start_ms': at(13, 0), 'reminders': [0, 720]});
    await settle();
    Map<String, Object?> inGoogle() => google.events['primary']!['${series}_20261013']!;
    expect(inGoogle()['start'], {'date': '2026-10-14'});

    await fromPhone('trash-late', const {}, kind: OpKind.delete);
    await settle();
    expect(inGoogle(), allOf(containsPair('status', 'confirmed'), containsPair('start', {'date': '2026-10-13'}), containsPair('end', {'date': '2026-10-14'})));
    expect((inGoogle()['reminders']! as Map)['overrides'], [{'method': 'popup', 'minutes': 240}]);
    final e = (await row('trash-late'))!;
    expect((e.deleted, e.startDate, e.reminders), (false, '2026-10-13', '[0,720]'));
  });

  test('SPEC §13.2: Undo after deleting a changed day brings it back as it was', () async {
    final id = await swim();
    final series = google.bySummary('primary', 'Swim')!['id'];
    Map<String, Object?> inGoogle(int day) => google.events['primary']!['${series}_202610${day}T230000Z']!;
    // The 17th was changed on a phone, the 31st on the wall.
    final late = RemoteEvent.localId(source, '${series}_20261017T230000Z');
    google.put('primary', {...inGoogle(17), 'location': 'Pool', 'description': 'Bring goggles', 'reminders': {'useDefault': false, 'overrides': [{'method': 'popup', 'minutes': 30}]}});
    await round();
    final before = [(await row(late))!, (await row('swim-gala'))!];

    Map<String, Object?> cancel(Event e) =>
        {'recurring_parent_id': id, 'original_start_ms': e.originalStartMs, 'source_id': source, 'title': e.title, 'start_ms': e.startMs, 'end_ms': e.endMs, 'status': 'cancelled'};
    for (final e in before) {
      await fromPhone(e.id, cancel(e));
    }
    await settle();
    expect([inGoogle(17)['status'], inGoogle(31)['status']], ['cancelled', 'cancelled']);
    expect(await swims(), ['10 Swim']);

    for (final e in before) {
      await fromPhone(e.id, {'status': 'confirmed'});
    }
    await settle();
    expect(await swims(), ['10 Swim', '17 Swim (late)', '31 Gala']);
    for (final was in before) {
      final e = (await row(was.id))!;
      expect((e.title, e.startMs, e.endMs, e.tz, e.location, e.notes, e.reminders), (was.title, was.startMs, was.endMs, was.tz, was.location, was.notes, was.reminders));
      final g = inGoogle(denver.dateOfMs(was.originalStartMs!).day);
      expect((g['status'], g['summary'], g['location'], g['description']), ('confirmed', was.title, was.location, was.notes));
      expect(((g['start']! as Map)['dateTime'], (g['end']! as Map)['dateTime']), (iso(was.startMs), iso(was.endMs)));
    }
    expect((inGoogle(17)['reminders']! as Map)['overrides'], [{'method': 'popup', 'minutes': 30}]);
  });

  test('SPEC §13.2: Undo after deleting a changed all-day day brings it back on its date', () async {
    await alex(const []);
    final series = google.put('primary', {'summary': 'Trash', 'recurrence': ['RRULE:FREQ=WEEKLY'], 'start': {'date': '2026-10-06'}, 'end': {'date': '2026-10-07'}})['id']! as String;
    await round();
    final id = RemoteEvent.localId(source, series);
    final day = {...newEvent('Trash (holiday)', 14), 'all_day': true, 'start_date': '2026-10-14', 'end_date': '2026-10-15', 'start_ms': at(14, 0), 'end_ms': at(15, 0), 'recurring_parent_id': id, 'original_start_ms': at(13, 0)};
    await fromPhone('trash-late', day);
    await settle();
    await fromPhone('trash-late', {'status': 'cancelled'});
    await settle();
    expect(google.events['primary']!['${series}_20261013']!['status'], 'cancelled');

    await fromPhone('trash-late', {'status': 'confirmed'});
    await settle();
    expect(google.events['primary']!['${series}_20261013'], allOf(containsPair('status', 'confirmed'), containsPair('summary', 'Trash (holiday)'), containsPair('start', {'date': '2026-10-14'}), containsPair('end', {'date': '2026-10-15'})));
    final e = (await row('trash-late'))!;
    expect((e.title, e.allDay, e.startDate, e.endDate, e.originalStartMs), ('Trash (holiday)', true, '2026-10-14', '2026-10-15', at(13, 0)));
  });

  test('SPEC §13.2: Undo gives a whole series back in Google, cut short, moved or deleted', () async {
    final id = await swim();
    final series = google.bySummary('primary', 'Swim')!['id']! as String;
    Future<Map<String, Event>> days() async => {for (final e in await (hub.db.select(hub.db.events)..where((t) => t.recurringParentId.equals(id))).get()) if (!e.deleted) e.id: e};
    final was = (await row(id))!, before = await days();
    expect(before, hasLength(3));

    /// What the wall writes for Undo: the columns it changed, and always where a row is and whether it is there.
    Future<void> back(Event e, [Map<String, Object?> fields = const {}]) => fromPhone(e.id, {...fields, 'source_id': e.sourceId, 'status': e.status, 'deleted': false});
    // Google's clock in the fake runs a few ms ahead, and nobody taps Undo that fast.
    Future<void> later() => Future<void>.delayed(const Duration(milliseconds: 200));
    Future<void> isBack(String after) async {
      await settle();
      expect(await swims(), ['10 Swim', '17 Swim (late)', '31 Gala'], reason: after);
      expect(shown('primary'), unorderedEquals(['Swim', 'Swim (late)', 'Gala']), reason: after);
      expect(google.events['primary']![series]!['recurrence'], ['RRULE:FREQ=WEEKLY;COUNT=4'], reason: after);
      expect(google.events['primary']!['${series}_20261024T230000Z']!['status'], 'cancelled', reason: after);
      final now = await days();
      for (final e in before.values) {
        expect((now[e.id]?.title, now[e.id]?.startMs, now[e.id]?.status), (e.title, e.startMs, e.status), reason: after);
      }
    }

    // "This and following" from the 17th on, an hour later: a new series.
    await fromPhone(id, {'rrule': 'FREQ=WEEKLY;UNTIL=20261017T225959Z'});
    for (final e in before.values) {
      await fromPhone(e.id, const {}, kind: OpKind.delete);
    }
    await fromPhone('late', {...newEvent('Swim', 17), 'start_ms': at(17, 18), 'end_ms': at(17, 19), 'rrule': 'FREQ=WEEKLY;COUNT=3', 'exdates': [at(24, 18)]});
    await fromPhone('late-31', {...newEvent('Gala', 31), 'start_ms': at(31, 17), 'end_ms': at(31, 18), 'recurring_parent_id': 'late', 'original_start_ms': at(31, 18)});
    await settle();
    expect(await swims(), ['10 Swim', '17 Swim', '31 Gala']);
    await later();
    await back(was, {'rrule': was.rrule});
    for (final e in before.values) {
      await back(e);
    }
    await fromPhone('late', const {}, kind: OpKind.delete);
    await fromPhone('late-31', const {}, kind: OpKind.delete);
    await isBack('this and following');

    // "All events", an hour later: the changed days come along, under new ids.
    await fromPhone(id, {'start_ms': at(10, 18), 'end_ms': at(10, 19), 'exdates': [at(24, 18)]});
    for (final e in before.values) {
      await fromPhone(e.id, const {}, kind: OpKind.delete);
    }
    await fromPhone('moved-31', {...newEvent('Gala', 31), 'start_ms': at(31, 17), 'end_ms': at(31, 18), 'recurring_parent_id': id, 'original_start_ms': at(31, 18)});
    await settle();
    expect(await swims(), ['10 Swim', '17 Swim', '31 Gala']);
    await later();
    await back(was, {'start_ms': was.startMs, 'end_ms': was.endMs, 'exdates': was.exdates});
    for (final e in before.values) {
      await back(e);
    }
    await fromPhone('moved-31', const {}, kind: OpKind.delete);
    await isBack('all events');

    // The whole series deleted.
    for (final e in [was, ...before.values]) {
      await fromPhone(e.id, const {}, kind: OpKind.delete);
    }
    await settle();
    expect(shown('primary'), isEmpty);
    await later();
    for (final e in [was, ...before.values]) {
      await back(e);
    }
    await isBack('deleted');
  });

  test('SPEC §13.2: a day deleted on a phone after the wall changed it keeps its name and times', () async {
    await swim();
    final series = google.bySummary('primary', 'Swim')!['id'];
    await fromPhone('swim-gala', {'title': 'Swim gala'});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    // Not even the answer to a get has more of it.
    final cancelled = google.put('primary', {'id': '${series}_20261031T230000Z', 'recurringEventId': series, 'originalStartTime': {'dateTime': iso(at(31, 17))}, 'status': 'cancelled'});
    await settle();
    expect(google.events['primary']![cancelled['id']]!['status'], 'cancelled');
    expect(await swims(), ['10 Swim', '17 Swim (late)']);
    final e = (await row('swim-gala'))!;
    expect((e.status, e.title, e.startMs, e.endMs), ('cancelled', 'Swim gala', at(31, 17), at(31, 18)));
  });

  test('SPEC §13.2: a changed day the series has no more goes with it; a later change on a phone outlives Undo', () async {
    final id = await swim();
    final series = google.bySummary('primary', 'Swim')!['id'];
    Map<String, Object?> inGoogle(int day) => google.events['primary']!['${series}_202610${day}T230000Z']!;
    // Google's clock in the fake runs a few ms ahead.
    Future<void> later() => Future<void>.delayed(const Duration(milliseconds: 100));

    // "This and following" from the 24th on: the series ends before the gala.
    await fromPhone(id, {'rrule': 'FREQ=WEEKLY;UNTIL=20261024T225959Z'});
    await fromPhone('swim-gala', const {}, kind: OpKind.delete);
    await settle();
    expect(inGoogle(31)['status'], 'cancelled');
    expect(await swims(), ['10 Swim', '17 Swim (late)']);

    // Undone on the wall, then changed on a phone before the Hub got to it.
    await fromPhone('swim-drag', {...newEvent('Swim', 10), 'start_ms': at(10, 19), 'end_ms': at(10, 20), 'recurring_parent_id': id, 'original_start_ms': at(10, 17)});
    await settle();
    await fromPhone('swim-drag', const {}, kind: OpKind.delete);
    await later();
    google.put('primary', {...inGoogle(10), 'summary': 'Swim test'});
    await settle();
    expect(await swims(), ['10 Swim test', '17 Swim (late)']);

    // Changed on a phone, then undone on the wall.
    google.put('primary', {...inGoogle(10), 'summary': 'Swim exam'});
    await later();
    await fromPhone('swim-drag', const {}, kind: OpKind.delete);
    await settle();
    expect((inGoogle(10)['status'], inGoogle(10)['summary']), ('confirmed', 'Swim'));
    expect(await swims(), ['10 Swim', '17 Swim (late)']);
  });

  test('SPEC §8.7: a household exported before events said which Google calendar they are in still moves them', () async {
    await alex(['Practice']);
    final export = {'id': 'old', 'source_id': source, 'remote_id': google.events['primary']!.keys.single, 'title': 'Practice', 'start_ms': at(12, 16), 'end_ms': at(12, 17)};
    await hub.context.kernel.importSnapshot({'tables': {'events': [export, {...export, 'id': 'wall', 'remote_id': null}]}});
    expect(((await row('old'))!.remoteSourceId, (await row('wall'))!.remoteSourceId), (source, null));
  });

  test('FR-CAL-03/H2: a device edit accepted during a Google pull is not overwritten and goes up next', () async {
    final ids = await alex(['Practice']);
    final id = ids['Practice']!;
    final entered = Completer<void>();
    final release = Completer<void>();
    debugGoogleBeforeImport = (sourceId) async {
      if (sourceId == source && !entered.isCompleted) {
        entered.complete();
        await release.future;
      }
    };
    addTearDown(() => debugGoogleBeforeImport = null);
    final pulled = round();
    await entered.future.timeout(const Duration(seconds: 5));
    // Accepted after the pull took its outbox snapshot but before it imports
    // Google's stale copy.
    await fromPhone(id, {'title': 'Edited on wall'});
    release.complete();
    await pulled;
    debugGoogleBeforeImport = null;
    final edited = (await row(id))!;
    expect(edited.title, 'Edited on wall');
    await round();
    expect(google.writes, contains('patch Edited on wall'));
    expect(google.events['primary']![edited.remoteId]!['summary'], 'Edited on wall');
    expect((await row(id))!.title, 'Edited on wall');
  });
}
