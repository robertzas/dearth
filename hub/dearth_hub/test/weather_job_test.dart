import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show Fetcher;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

/// Open-Meteo, the National Weather Service and Weather Underground, each up
/// or down, with what they were asked.
class _FakeSky {
  final asked = <Uri>[];
  bool forecastDown = false, alertsDown = false, stationDown = false;
  double temp = 11, stationTemp = 18.5;
  List<String> alerts = const [];

  Iterable<Uri> get stationCalls => asked.where((u) => u.host == 'api.weather.com');

  static int get _nowS => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  Future<http.Response> handle(http.Request req) async {
    asked.add(req.url);
    final path = req.url.path;
    http.Response json(Object body) => http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
    final down = http.Response('', 503);
    switch (req.url.host) {
      case 'api.open-meteo.com':
        if (forecastDown) return down;
        final hour = _nowS - _nowS % 3600;
        return json({
          'utc_offset_seconds': 0,
          'current': {'time': _nowS, 'temperature_2m': temp, 'weather_code': 0, 'is_day': 1},
          'hourly': {
            'time': [for (var i = 0; i < 24; i++) hour + i * 3600],
            'temperature_2m': [for (var i = 0; i < 24; i++) temp + i],
          },
          'daily': {
            'time': [for (var i = 0; i < 10; i++) hour + i * 86400],
            'temperature_2m_max': [for (var i = 0; i < 10; i++) 20 + i],
          },
        });
      case 'api.weather.gov' when path == '/alerts/active':
        if (alertsDown) return down;
        return json({
          'features': [
            for (final a in alerts) {'properties': {'id': a, 'event': a, 'severity': 'Severe', 'ends': DateTime.now().toUtc().add(const Duration(hours: 3)).toIso8601String()}},
          ],
        });
      case 'api.weather.gov':
        return http.Response('', 404); // no official station nearby
      case 'api.weather.com' when path == '/v2/pws/observations/current':
        if (stationDown) return http.Response('', 401);
        return json({
          'observations': [
            {'epoch': _nowS, 'neighborhood': 'Backyard', 'metric': {'temp': stationTemp}},
          ],
        });
      default:
        return http.Response('', 404);
    }
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late DearthHub hub;
  late _FakeSky sky;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-weather-test');
    sky = _FakeSky();
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', adminPassword: 'test-admin', jobsEnabled: false),
      inMemory: true,
      listen: false,
      fetcher: Fetcher(client: MockClient(sky.handle), maxRetries: 0, sleep: (_) async {}),
    );
  });

  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  Future<void> liveIn(String label, {double lat = 39.71, double lon = -104.7}) =>
      hub.context.kernel.upsert('households', Ids.household, {'lat': lat, 'lon': lon, 'timezone': 'America/Denver', 'country_code': 'US', 'location_label': label});
  Future<void> addStation() async {
    await hub.context.vault.putJson(SecretIds.wunderground, {'apiKey': 'SECRET-123'});
    await hub.context.integrations.putSetting(SettingKeys.weatherStation, {'stationId': ' KCOAURORA123 ', 'useWuForecast': false});
  }

  Future<void> run() => hub.context.scheduler.runAndWait('weather');
  Future<WeatherReport?> report() async => WeatherReport.tryDecode((await hub.context.kernel.store.readRow('weather_reports', Ids.weather))?['data'] as String?);
  Map<String, Object?> health() => hub.context.integrations.status['weather']!;
  Duration nextDelay() => hub.context.scheduler.jobs.firstWhere((j) => j.id == 'weather').nextDelay();

  test('FR-ADM-05: with no location nobody is asked, and Settings says what is missing', () async {
    await run();
    expect(sky.asked, isEmpty);
    expect(await report(), isNull);
    expect(health()['ok'], isFalse);
    expect(health()['message'], contains('Set the household location'));

    await liveIn('Aurora, CO');
    await run();
    expect((await report())!.locationLabel, 'Aurora, CO');
    expect(health()['ok'], isTrue);
  });

  test('FR-WX-09: a source that is down leaves its part of the report as it was, and Settings names it', () async {
    await liveIn('Aurora, CO');
    sky.alerts = ['Winter Storm Warning'];
    await run();
    final before = (await report())!;
    expect(before.current!.tempC, 11);
    expect(before.hourly, hasLength(24));
    expect(before.daily, hasLength(10));

    sky
      ..forecastDown = true
      ..alerts = const [];
    await run();
    final kept = (await report())!;
    expect(kept.current!.tempC, 11);
    expect(kept.hourly, hasLength(24));
    expect(kept.daily, hasLength(10));
    expect(kept.alerts, isEmpty, reason: 'the sources that answered are still new');
    expect(health()['message'], contains('open-meteo'));

    sky
      ..forecastDown = false
      ..alertsDown = true
      ..temp = 14
      ..alerts = ['Flood Watch'];
    await run();
    final back = (await report())!;
    expect(back.current!.tempC, 14);
    expect(back.alerts, isEmpty);
    expect(health()['message'], allOf(contains('nws-alerts'), isNot(contains('open-meteo'))));
  });

  test('FR-WX-09: with every source down from the start nothing is written, and the next run recovers', () async {
    await liveIn('Aurora, CO');
    sky
      ..forecastDown = true
      ..alertsDown = true;
    await run();
    expect(await report(), isNull);
    expect((await hub.context.jobs.read('weather'))!.lastError, contains('All weather sources failed'));
    expect(health()['ok'], isFalse, reason: 'FR-ADM-05: Settings says so too');
    expect(health()['message'], contains('All weather sources failed'));

    sky
      ..forecastDown = false
      ..alertsDown = false;
    await run();
    expect((await report())!.current!.tempC, 11);
    expect((await hub.context.jobs.read('weather'))!.lastError, isNull);
    expect(health()['ok'], isTrue);
  });

  test("FR-WX-03: the family's own station gives the current weather, and its key stays on the Hub", () async {
    await liveIn('Aurora, CO');
    await addStation();
    await run();
    expect(sky.stationCalls.single.queryParameters, containsPair('stationId', 'KCOAURORA123'));
    expect(sky.stationCalls.single.queryParameters, containsPair('apiKey', 'SECRET-123'));
    final own = (await report())!;
    expect(own.current!.tempC, 18.5);
    expect(own.current!.source, 'pws:KCOAURORA123');
    expect(own.hourly, hasLength(24), reason: 'a station has no forecast');

    sky.stationDown = true;
    await run();
    expect((await report())!.current!.tempC, 11, reason: 'Open-Meteo stands in');
    expect(health()['message'], contains('wunderground'));
    final synced = await hub.db.select(hub.db.opLog).get();
    expect(synced.map((o) => o.opJson), everyElement(isNot(contains('SECRET-123'))));
  });

  test('SPEC §14.3: every 10 minutes, 5 with a station, or as often as the household chose', () async {
    await liveIn('Aurora, CO');
    await run();
    expect(nextDelay(), const Duration(minutes: 10));
    await addStation();
    await run();
    expect(nextDelay(), const Duration(minutes: 5));
    await hub.context.integrations.putSetting(SettingKeys.weatherRefresh, {'minutes': 30});
    await run();
    expect(nextDelay(), const Duration(minutes: 30));
  });

  test('a household that moves gets the weather there without waiting for the next run', () async {
    await liveIn('Aurora, CO');
    await run();
    await liveIn('Duluth, MN', lat: 46.79, lon: -92.1);
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while ((await report())!.locationLabel != 'Duluth, MN' && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect((await report())!.locationLabel, 'Duluth, MN');
    expect(sky.asked.last.toString(), anyOf(contains('46.79'), contains('46.7900')));
  });
}
