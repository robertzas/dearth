import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show Fetcher;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logging/logging.dart';
import 'package:test/test.dart';

/// Calendar feeds by address, with what was asked. A feed with an etag
/// answers 304 to whoever has it, as school and club servers do.
class _FakeFeeds {
  final bodies = <String, String>{};
  final etags = <String, String>{};
  final failing = <String, int>{};

  /// Answers sent as they are, whatever was asked for.
  final raw = <String, http.Response>{};

  /// Thrown by the handler, as a broken connection or a client error would.
  final errors = <String, Object>{};
  final asked = <http.Request>[];

  Iterable<String> get addresses => asked.map((r) => '${r.url}');

  Future<http.Response> handle(http.Request req) async {
    asked.add(req);
    final url = '${req.url}';
    if (errors[url] case final e?) throw e;
    if (failing[url] case final status?) return http.Response('', status);
    if (raw[url] case final answer?) return answer;
    final body = bodies[url];
    if (body == null) return http.Response('', 404);
    final etag = etags[url];
    if (etag != null && req.headers['If-None-Match'] == etag) return http.Response('', 304);
    return http.Response(body, 200, headers: {'content-type': 'text/calendar; charset=utf-8', 'etag': ?etag});
  }
}

String _feed(List<String> events) => ['BEGIN:VCALENDAR', ...events, 'END:VCALENDAR', ''].join('\r\n');

/// An hour on [day] (`YYYYMMDD`) from 15:00 UTC, last changed at [changed].
String _event(String uid, String title, {String day = '20261015', String changed = '20260901T000000Z', List<String> also = const []}) => [
      'BEGIN:VEVENT',
      'UID:$uid',
      'DTSTART:${day}T150000Z',
      'DTEND:${day}T160000Z',
      'SUMMARY:$title',
      'LAST-MODIFIED:$changed',
      ...also,
      'END:VEVENT',
    ].join('\r\n');

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const school = 'https://school.test/cal.ics';
  const club = 'https://club.test/cal.ics';
  late Directory dir;
  late DearthHub hub;
  late _FakeFeeds feeds;

  /// The tables of each write, as the displays get them.
  late List<List<String>> writes;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-ics-test');
    feeds = _FakeFeeds();
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, adminPassword: 'test-admin', jobsEnabled: false),
      inMemory: true,
      listen: false,
      fetcher: Fetcher(client: MockClient(feeds.handle), maxRetries: 0, sleep: (_) async {}),
    );
    await hub.context.kernel.upsert('households', Ids.household, {'timezone': 'America/Denver'});
    writes = [];
    hub.context.kernel.addListener((ops, _) => writes.add([for (final o in ops) o.op.table]));
  });

  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  Future<String> subscribe(String url, {bool enabled = true}) =>
      hub.context.kernel.create('calendar_sources', {'kind': 'ics', 'name': 'Feed', 'url': url, 'writable': false, 'enabled': enabled});
  Future<void> run() => hub.context.scheduler.runAndWait('ics');
  Future<CalendarSource> source(String id) => (hub.db.select(hub.db.calendarSources)..where((t) => t.id.equals(id))).getSingle();
  Future<List<Event>> rows(String source) => (hub.db.select(hub.db.events)..where((t) => t.sourceId.equals(source))).get();
  Future<Map<String, Event>> live(String source) async => {for (final e in await rows(source)) if (!e.deleted) e.remoteId!: e};
  int eventOps() => writes.expand((w) => w).where((t) => t == 'events').length;

  /// The feed was last fetched [ago].
  Future<void> fetched(String source, Duration ago) async {
    final jobs = hub.context.jobs;
    await jobs.write('ics:$source', data: {...await jobs.data('ics:$source'), 'fetchedMs': DateTime.now().subtract(ago).millisecondsSinceEpoch});
  }

  /// Clears the exponential failure backoff, as time passing would.
  Future<void> clearBackoff(String source) async {
    final jobs = hub.context.jobs;
    await jobs.write('ics:$source', data: Map<String, Object?>.from(await jobs.data('ics:$source'))..remove('nextTryMs')..remove('failures'));
  }

  Future<void> later(String source) async {
    await fetched(source, const Duration(hours: 7));
    writes.clear();
    await run();
  }

  test('SPEC §13.3: a feed is fetched every six hours, and one that has not changed writes nothing', () async {
    feeds.bodies[school] = _feed([_event('a@x', 'Conferences')]);
    feeds.etags[school] = '"v1"';
    final id = await subscribe(school);
    await run();
    expect((await live(id)).values.single.title, 'Conferences');
    expect((await source(id)).status, 'ok · 1 events');
    expect(feeds.asked.single.headers, isNot(contains('If-None-Match')));

    await run();
    await fetched(id, const Duration(hours: 5, minutes: 50));
    await run();
    expect(feeds.asked, hasLength(1), reason: 'not six hours yet');

    await later(id);
    expect(feeds.asked, hasLength(2));
    expect(feeds.asked.last.headers['If-None-Match'], '"v1"');
    expect(writes, isEmpty);
    expect(await live(id), hasLength(1), reason: '304 has no body: it is not an empty calendar');

    await run();
    expect(feeds.asked, hasLength(2), reason: 'a 304 counts as fetched');
    await later(id);
    expect(feeds.asked.last.headers['If-None-Match'], '"v1"', reason: 'and keeps the etag');
    expect(writes, isEmpty);

    feeds.bodies[school] = _feed([_event('a@x', 'Conferences'), _event('b@x', 'Book fair')]);
    feeds.etags[school] = '"v2"';
    await later(id);
    expect((await live(id)).keys, unorderedEquals(['a@x', 'b@x']));
    await later(id);
    expect(feeds.asked.last.headers['If-None-Match'], '"v2"');
  });

  test('SPEC §13.3: only the events that changed are written, and what the family added to them stays', () async {
    feeds.bodies[school] = _feed([_event('a@x', 'Conferences'), _event('b@x', 'Book fair')]);
    final id = await subscribe(school);
    await run();
    final before = await live(id);
    await hub.context.kernel.upsert('events', before['a@x']!.id, {'profile_ids': ['p-ava'], 'icon': '🍎', 'countdown': true});

    feeds.bodies[school] = _feed([_event('a@x', 'Conferences (moved)', day: '20261016', changed: '20260902T000000Z'), _event('b@x', 'Book fair')]);
    await later(id);
    expect(eventOps(), 1);
    final moved = (await live(id))['a@x']!;
    expect(moved.id, before['a@x']!.id);
    expect(moved.title, 'Conferences (moved)');
    expect(moved.startMs, DateTime.utc(2026, 10, 16, 15).millisecondsSinceEpoch);
    expect((moved.profileIds, moved.icon, moved.countdown), ('["p-ava"]', '🍎', true));
  });

  test('SPEC §13.3: a feed that stamps the time of download (DTSTAMP) writes only what changed', () async {
    String feed(String stamp, {String swimming = 'Swimming'}) {
      String event(String uid, String title, String day, [List<String> also = const []]) =>
          ['BEGIN:VEVENT', 'UID:$uid', 'DTSTAMP:$stamp', 'SUMMARY:$title', 'DTSTART$day', ...also, 'END:VEVENT'].join('\r\n');
      return _feed([
        event('a@x', swimming, ':20261005T150000Z', ['RRULE:FREQ=WEEKLY;COUNT=4', 'EXDATE:20261026T150000Z', 'LOCATION:Pool', 'DESCRIPTION:Bring a towel']),
        event('a@x', 'Swimming gala', ':20261013T150000Z', ['RECURRENCE-ID:20261012T150000Z']),
        event('a@x', 'Swimming', ':20261019T150000Z', ['RECURRENCE-ID:20261019T150000Z', 'STATUS:CANCELLED']),
        event('b@x', 'No school', ';VALUE=DATE:20261016'),
      ]);
    }

    feeds.bodies[school] = feed('20260901T000000Z');
    final id = await subscribe(school);
    await run();
    final before = await live(id);
    expect(before, hasLength(4));

    feeds.bodies[school] = feed('20260901T060000Z');
    await later(id);
    expect(feeds.asked, hasLength(2));
    expect(eventOps(), 0);
    expect(await live(id), before);

    feeds.bodies[school] = feed('20260901T120000Z', swimming: 'Swimming club');
    await later(id);
    expect(eventOps(), 1);
    expect((await live(id))['a@x']!.title, 'Swimming club');
  });

  test('SPEC §13.3: of an event listed twice in a feed the last one counts, every time', () async {
    String feed(String stamp) => _feed([
          for (final title in ['Old title', 'New title']) 'BEGIN:VEVENT\r\nUID:a@x\r\nDTSTAMP:$stamp\r\nDTSTART:20261015T150000Z\r\nSUMMARY:$title\r\nEND:VEVENT',
        ]);
    feeds.bodies[school] = feed('20260901T000000Z');
    final id = await subscribe(school);
    await run();
    expect((await live(id)).values.single.title, 'New title');
    feeds.bodies[school] = feed('20260901T060000Z');
    await later(id);
    expect((await live(id)).values.single.title, 'New title');
  });

  test('SPEC §13.3: an event that leaves the feed, or is called off, goes, and comes back as the same one', () async {
    final a = _event('a@x', 'Conferences');
    feeds.bodies[school] = _feed([a, _event('b@x', 'Book fair'), _event('c@x', 'Never held', also: ['STATUS:CANCELLED'])]);
    final id = await subscribe(school);
    await run();
    final before = await live(id);
    expect(before.keys, unorderedEquals(['a@x', 'b@x']));
    await hub.context.kernel.upsert('events', before['b@x']!.id, {'profile_ids': ['p-ava']});

    feeds.bodies[school] = _feed([_event('a@x', 'Conferences', changed: '20260902T000000Z', also: ['STATUS:CANCELLED'])]);
    await later(id);
    expect(await live(id), isEmpty);
    expect((await source(id)).status, 'ok · 0 events');

    feeds.bodies[school] = _feed([a, _event('b@x', 'Book fair')]);
    await later(id);
    final back = await live(id);
    expect({for (final e in back.values) e.id}, {for (final e in before.values) e.id});
    expect(back['b@x']!.profileIds, '["p-ava"]');
  });

  test('SPEC §13.3: a changed day belongs to its series, and a cancelled one takes only that day', () async {
    feeds.bodies[school] = _feed([
      _event('a@x', 'Swimming', day: '20261005', also: ['RRULE:FREQ=WEEKLY;COUNT=4']),
      _event('a@x', 'Swimming gala', day: '20261013', also: ['RECURRENCE-ID:20261012T150000Z']),
      _event('a@x', 'Swimming', day: '20261019', also: ['RECURRENCE-ID:20261019T150000Z', 'STATUS:CANCELLED']),
    ]);
    final id = await subscribe(school);
    await run();
    final events = await live(id);
    final series = events['a@x']!;
    expect(series.rrule, 'FREQ=WEEKLY;COUNT=4');
    final gala = events['a@x#20261012T150000Z']!;
    expect((gala.recurringParentId, gala.originalStartMs, gala.title), (series.id, DateTime.utc(2026, 10, 12, 15).millisecondsSinceEpoch, 'Swimming gala'));
    final off = events['a@x#20261019T150000Z']!;
    expect((off.recurringParentId, off.originalStartMs, off.status), (series.id, DateTime.utc(2026, 10, 19, 15).millisecondsSinceEpoch, 'cancelled'));
  });

  test("SPEC §13.3: a time without a zone is the household's", () async {
    feeds.bodies[school] = _feed(['BEGIN:VEVENT\r\nUID:a@x\r\nDTSTART:20261015T080000\r\nSUMMARY:Early start\r\nEND:VEVENT']);
    final id = await subscribe(school);
    await run();
    expect((await live(id)).values.single.startMs, HouseholdTime.named('America/Denver').msAt(const LocalDate(2026, 10, 15), 8));
  });

  test('SPEC §13.3: a feed that is down keeps its events and says so, the others go on, and it is asked again next run', () async {
    feeds.bodies[school] = _feed([_event('a@x', 'Conferences')]);
    feeds.bodies[club] = _feed([_event('b@x', 'Practice')]);
    final down = await subscribe(school);
    final up = await subscribe(club);
    await run();

    feeds.failing[school] = 503;
    feeds.bodies[club] = _feed([_event('b@x', 'Practice'), _event('c@x', 'Match')]);
    await fetched(up, const Duration(hours: 7));
    await later(down);
    expect(await live(down), hasLength(1));
    expect((await source(down)).status, startsWith('error · HTTP 503'));
    expect(await live(up), hasLength(2));
    expect((await source(up)).status, 'ok · 2 events');

    writes.clear();
    await run();
    expect(writes, isEmpty, reason: 'the same error again is nothing new');

    // Each failure backs off exponentially; the first retry is not until
    // 15 minutes have passed (HUB-19).
    feeds.failing.clear();
    feeds.asked.clear();
    await run();
    expect(feeds.addresses, isEmpty, reason: 'a failed feed waits out its backoff');
    await clearBackoff(down);
    await fetched(down, const Duration(hours: 7));
    await run();
    expect(feeds.addresses, [school], reason: 'once backoff clears, the next run retries at once');
    expect((await source(down)).status, 'ok · 1 events');
  });

  test('SPEC §13.3: a feed that is back after an error says ok, also when it has not changed', () async {
    feeds.bodies[school] = _feed([
      _event('a@x', 'Swimming', day: '20261005', also: ['RRULE:FREQ=WEEKLY;COUNT=4']),
      _event('a@x', 'Swimming', day: '20261019', also: ['RECURRENCE-ID:20261019T150000Z', 'STATUS:CANCELLED']),
      _event('b@x', 'Book fair'),
    ]);
    feeds.etags[school] = '"v1"';
    final id = await subscribe(school);
    await run();
    final fine = (await source(id)).status;
    expect(fine, 'ok · 2 events');

    feeds.failing[school] = 503;
    await later(id);
    expect((await source(id)).status, startsWith('error · HTTP 503'));

    feeds.failing.clear();
    await clearBackoff(id);
    await fetched(id, const Duration(hours: 7));
    await run();
    expect(feeds.asked.last.headers['If-None-Match'], '"v1"');
    expect((await source(id)).status, fine);
  });

  test('SPEC §13.3: a web page in place of the feed is an error, and the events stay', () async {
    feeds.bodies[school] = _feed([_event('a@x', 'Conferences')]);
    final id = await subscribe(school);
    await run();

    feeds.raw[school] = http.Response('<html><body>Please sign in</body></html>', 200, headers: {'content-type': 'text/html', 'etag': '"page"'});
    await later(id);
    expect(await live(id), hasLength(1));
    expect((await source(id)).status, 'error · The link opens something that isn’t a calendar');

    feeds.raw.clear();
    feeds.asked.clear();
    await clearBackoff(id);
    await fetched(id, const Duration(hours: 7));
    await run();
    expect(feeds.asked.single.headers, isNot(contains('If-None-Match')), reason: "the page's etag isn't the feed's");
    expect((await source(id)).status, 'ok · 1 events');

    feeds.bodies[school] = _feed(const []);
    await later(id);
    expect(await live(id), isEmpty, reason: 'a calendar without events is one');
  });

  test('SPEC §13.3: a feed is UTF-8 unless its server says otherwise', () async {
    final text = _feed([_event('a@x', 'École')]);
    Future<String> title(List<int> bytes, String type) async {
      feeds.raw[school] = http.Response.bytes(bytes, 200, headers: {'content-type': type});
      final id = await subscribe(school);
      await run();
      return (await live(id)).values.single.title;
    }

    expect(await title(utf8.encode(text), 'text/calendar'), 'École');
    expect(await title(utf8.encode(text), 'text/calendar; charset="UTF-8"'), 'École');
    expect(await title(latin1.encode(text), 'text/calendar; charset=ISO-8859-1'), 'École');
    expect(await title(latin1.encode(text), 'text/calendar'), 'École', reason: 'not UTF-8 after all');
  });

  test('SPEC §13.3: events an older Hub read garbled are put right, though neither they nor the feed changed', () async {
    feeds.bodies[school] = _feed([_event('a@x', 'École'), _event('b@x', 'Book fair')]);
    feeds.etags[school] = '"v1"';
    final id = await subscribe(school);
    await run();
    final event = (await live(id))['a@x']!;
    await hub.context.kernel.upsert('events', event.id, {'title': 'Ã‰cole'});
    await hub.context.jobs.write('ics:$id', data: {'etag': '"v1"'}); // as it was kept

    await later(id);
    expect((await live(id))['a@x']!.title, 'École');
    expect(eventOps(), 1);
    await later(id);
    expect(feeds.asked.last.headers['If-None-Match'], '"v1"');
  });

  test('SPEC §13.3: a link that cannot be read says so and stops no other feed', () async {
    feeds.bodies[school] = _feed([_event('a@x', 'Conferences')]);
    final bad = await subscribe('https://[bad/x.ics');
    final good = await subscribe(school);
    await run();
    expect((await source(bad)).status, 'error · This link isn’t a web address');
    expect(await live(good), hasLength(1));
  });

  test('H1: a non-http(s) feed URL left in the database is refused before any fetch', () async {
    feeds.bodies[school] = _feed([_event('a@x', 'Conferences')]);
    final id = await subscribe('ftp://school.test/cal.ics');
    await run();
    expect((await source(id)).status, 'error · This link isn’t a web address');
    expect(feeds.asked, isEmpty, reason: 'no request leaves for a non-web scheme');
  });

  test('SEC: ICS status and logs never expose URL path or query tokens', () async {
    const secret = 'https://school.test/calendar/private-PATHTOKEN/feed.ics?token=QUERYSECRET';
    feeds.errors[secret] = http.ClientException('Failed $secret');
    final id = await subscribe(secret);
    final logs = <String>[];
    final sub = Logger.root.onRecord.listen((r) => logs.add('${r.message} ${r.error ?? ''}'));
    addTearDown(sub.cancel);
    await run();
    final state = (await source(id)).status!;
    expect(state, startsWith('error ·'));
    final all = '$state\n${logs.join('\n')}';
    expect(all, isNot(contains('PATHTOKEN')));
    expect(all, isNot(contains('QUERYSECRET')));
    expect(all, isNot(contains('private-')));
  });

  test('SPEC §13.3: webcal links are fetched over https; a feed that is off, removed or has no link is not', () async {
    feeds.bodies[school] = _feed([_event('a@x', 'Conferences')]);
    final id = await subscribe('WEBCAL://school.test/cal.ics');
    await subscribe(club, enabled: false);
    await subscribe('');
    final removed = await subscribe('https://gone.test/cal.ics');
    await hub.context.kernel.write([hub.context.kernel.mutator.makeOp('calendar_sources', removed, const {}, kind: OpKind.delete)]);
    await run();
    expect(feeds.addresses, [school]);
    expect(await live(id), hasLength(1));
  });

  test('SPEC §13.3: a big feed reaches the displays 500 events to a write', () async {
    feeds.bodies[school] = _feed([for (var i = 0; i < 1200; i++) _event('$i@x', 'Match $i')]);
    final id = await subscribe(school);
    writes.clear();
    await run();
    expect([for (final w in writes) if (w.contains('events')) w.length], [500, 500, 200]);
    expect(await live(id), hasLength(1200));

    feeds.bodies[school] = _feed([_event('0@x', 'Match 0')]);
    await later(id);
    expect([for (final w in writes) if (w.contains('events')) w.length], [500, 500, 199]);
    expect((await live(id)).keys, ['0@x']);
  });
}
