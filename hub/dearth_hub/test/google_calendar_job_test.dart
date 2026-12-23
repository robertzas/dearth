import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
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
    if (s.length == 5 && r.method == 'GET') return ok({'items': all.values.toList(), 'nextSyncToken': 'sync${++_n}'});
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
    final instance = series == null ? const <String, Object?>{} : {'recurringEventId': series['id'], 'originalStartTime': {'dateTime': id.substring(id.lastIndexOf('_') + 1)}};
    if (r.method == 'GET') return ok(existing!);
    final match = r.headers['If-Match'];
    if (match != null && existing != null && match != existing['etag']) return http.Response('changed', 412);
    if (r.method == 'PATCH') {
      final e = put(cal, {...?existing, ...instance, ...body(), 'id': id});
      writes.add('patch ${e['summary']}');
      return ok(e);
    }
    if (r.method == 'DELETE') {
      if (existing?['status'] == 'cancelled') return http.Response('gone', 410);
      put(cal, {...?existing, ...instance, 'id': id, 'status': 'cancelled'});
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
  const phone = DeviceIdentity(deviceId: 'phone', role: 'phone', admin: true);
  final denver = HouseholdTime.named('America/Denver');

  Future<DearthHub> start() => DearthHub.start(
        HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, adminPassword: 'test-admin', jobsEnabled: false),
        listen: false,
        fetcher: Fetcher(client: MockClient(google.handle), maxRetries: 1, sleep: (_) async {}),
      );

  /// What signing in to Google leaves on the Hub.
  Future<void> signIn({Duration expiresIn = const Duration(days: 1)}) => hub.context.vault.putJson('${SecretIds.googleAccountPrefix}a@example.com', {
        'email': 'a@example.com',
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
        title: EventDraft.localId(source, google.put('primary', {'summary': title, 'start': {'dateTime': iso(at(12 + i, 16))}, 'end': {'dateTime': iso(at(12 + i, 17))}})['id']! as String),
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
    final practiceId = EventDraft.localId(source, practice['id']! as String), dinnerId = EventDraft.localId(source, dinner['id']! as String);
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
    Map<String, Object?> inGoogle(String was) => google.events['primary']!.values.singleWhere((e) => EventDraft.localId(source, e['id']! as String) == ids[was]);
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
}
