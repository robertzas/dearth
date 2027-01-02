import 'dart:async';
import 'dart:convert';

import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

/// A Home Assistant WebSocket the test speaks for.
class FakeHa implements HaChannel {
  final _in = StreamController<String>();
  final sent = <Map<String, Object?>>[];
  final _sent = StreamController<Map<String, Object?>>.broadcast();
  bool closed = false;

  @override
  Stream<String> get messages => _in.stream;

  @override
  void send(String frame) {
    final m = jsonDecode(frame) as Map<String, Object?>;
    sent.add(m);
    _sent.add(m);
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    unawaited(_in.close());
  }

  void push(Object m) {
    if (!closed) _in.add(jsonEncode(m));
  }

  Future<Map<String, Object?>> next(String type) =>
      sent.where((m) => m['type'] == type).isNotEmpty ? Future.value(sent.lastWhere((m) => m['type'] == type)) : _sent.stream.firstWhere((m) => m['type'] == type).timeout(const Duration(seconds: 2));
}

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 10));

void main() {
  group('FR-HA-03: what rings', () {
    test('an event entity rings on each new press, not when it comes back from unavailable', () {
      expect(doorbellRang('event.front_door', '2026-12-09T10:00:00Z', '2026-12-09T10:05:00Z'), isTrue);
      expect(doorbellRang('event.front_door', 'unknown', '2026-12-09T10:05:00Z'), isTrue, reason: 'the first press since the integration was set up');
      expect(doorbellRang('event.front_door', 'unavailable', '2026-12-09T10:05:00Z'), isFalse, reason: 'a restart restores the last press');
      expect(doorbellRang('event.front_door', '2026-12-09T10:05:00Z', 'unavailable'), isFalse);
      expect(doorbellRang('event.front_door', null, '2026-12-09T10:05:00Z'), isFalse, reason: 'first sight is no press');
      expect(doorbellRang('button.chime', '2026-12-09T10:00:00Z', '2026-12-09T10:05:00Z'), isTrue);
    });

    test('a binary sensor rings going off to on, and only then', () {
      expect(doorbellRang('binary_sensor.doorbell', 'off', 'on'), isTrue);
      expect(doorbellRang('binary_sensor.doorbell', 'on', 'off'), isFalse);
      expect(doorbellRang('binary_sensor.doorbell', 'unavailable', 'on'), isFalse);
      expect(doorbellRang('input_boolean.visitor', 'off', 'on'), isTrue);
    });

    test('the picker lists event entities and doorbell-sounding switches, not every sensor', () {
      HaEntity e(String id, [String? name, String? dc]) => HaEntity(id: id, name: name ?? id, state: 'off', deviceClass: dc);
      expect(likelyDoorbell(e('event.front_door_ding')), isTrue);
      expect(likelyDoorbell(e('binary_sensor.front_doorbell')), isTrue);
      expect(likelyDoorbell(e('binary_sensor.x1', 'Visitor button')), isTrue);
      expect(likelyDoorbell(e('binary_sensor.kitchen_window', 'Kitchen window', 'window')), isFalse);
      expect(likelyDoorbell(e('light.porch')), isFalse);
    });

    test('addresses', () {
      expect(parseHomeAssistantUrl('homeassistant.local:8123').toString(), 'http://homeassistant.local:8123');
      expect(parseHomeAssistantUrl('https://ha.example.com/lovelace/0').toString(), 'https://ha.example.com');
      expect(parseHomeAssistantUrl('ftp://x'), isNull);
      expect(parseHomeAssistantUrl(''), isNull);
      expect(homeAssistantSocketUri(Uri.parse('https://ha.example.com')).toString(), 'wss://ha.example.com/api/websocket');
      expect(homeAssistantSocketUri(Uri.parse('http://10.0.1.5:8123')).toString(), 'ws://10.0.1.5:8123/api/websocket');
      expect(isEntityId('event.front_door'), isTrue);
      expect(isEntityId('front door'), isFalse);
    });
  });

  group('FR-HA-03: the link', () {
    late List<FakeHa> sockets;
    late List<Uri> dialed;
    late List<DoorbellRing> rings;
    late List<HaLinkStatus> statuses;
    late HomeAssistantLink link;

    HomeAssistantLink make({List<String> doorbells = const ['event.front_door', 'binary_sensor.side_bell']}) => link = HomeAssistantLink(
          connect: (uri) async {
            dialed.add(uri);
            final s = FakeHa();
            sockets.add(s);
            return s;
          },
          base: Uri.parse('http://ha.test:8123'),
          token: 'secret-token',
          doorbells: doorbells,
          onRing: rings.add,
          onStatus: statuses.add,
          retryDelay: (_) => Duration.zero,
          authRetry: const Duration(milliseconds: 50),
        );

    setUp(() {
      sockets = [];
      dialed = [];
      rings = [];
      statuses = [];
    });

    tearDown(() => link.stop());

    Future<FakeHa> connected() async {
      while (sockets.isEmpty) {
        await _settle();
      }
      final ha = sockets.last;
      ha.push({'type': 'auth_required', 'ha_version': '2026.12.0'});
      final auth = await ha.next('auth');
      expect(auth['access_token'], 'secret-token');
      ha.push({'type': 'auth_ok', 'ha_version': '2026.12.0'});
      await ha.next('subscribe_entities');
      return ha;
    }

    test('authenticates, listens for dearth_doorbell and watches the doorbells', () async {
      make().start();
      final ha = await connected();
      expect(dialed.single.toString(), 'ws://ha.test:8123/api/websocket');
      final events = ha.sent.firstWhere((m) => m['type'] == 'subscribe_events');
      expect(events['event_type'], kDoorbellEvent);
      final entities = ha.sent.firstWhere((m) => m['type'] == 'subscribe_entities');
      expect(entities['entity_ids'], ['event.front_door', 'binary_sensor.side_bell']);
      expect(statuses.last.phase, HaLinkPhase.connected);
    });

    test('a press on a watched entity rings with its name; the first state and a restore do not', () async {
      make().start();
      final ha = await connected();
      final id = ha.sent.firstWhere((m) => m['type'] == 'subscribe_entities')['id'];
      ha.push({
        'id': id,
        'type': 'event',
        'event': {
          'a': {
            'event.front_door': {'s': '2026-12-09T10:00:00.000+00:00', 'a': {'friendly_name': 'Front Door Ding', 'event_type': 'ring'}},
            'binary_sensor.side_bell': {'s': 'off', 'a': {'friendly_name': 'Side bell'}},
          },
        },
      });
      await _settle();
      expect(rings, isEmpty, reason: 'subscribing lists the current states');
      ha.push({
        'id': id,
        'type': 'event',
        'event': {
          'c': {
            'event.front_door': {'+': {'s': '2026-12-09T10:05:00.000+00:00', 'lc': 1.0}},
          },
        },
      });
      await _settle();
      expect(rings.single.entityId, 'event.front_door');
      expect(rings.single.name, 'Front Door Ding');
      // HA batches messages into an array when it can.
      ha.push([
        {'id': id, 'type': 'event', 'event': {'c': {'binary_sensor.side_bell': {'+': {'s': 'unavailable'}}}}},
        {'id': id, 'type': 'event', 'event': {'c': {'binary_sensor.side_bell': {'+': {'s': 'on'}}}}},
      ]);
      await _settle();
      expect(rings, hasLength(1), reason: 'unavailable → on is the sensor coming back, not a ring');
      ha.push({'id': id, 'type': 'event', 'event': {'c': {'binary_sensor.side_bell': {'+': {'s': 'off'}}}}});
      ha.push({'id': id, 'type': 'event', 'event': {'c': {'binary_sensor.side_bell': {'+': {'s': 'on'}}}}});
      await _settle();
      expect(rings.last.name, 'Side bell');
      expect(rings, hasLength(2));
    });

    test('an automation’s dearth_doorbell event rings with its camera and name', () async {
      make(doorbells: const []).start();
      while (sockets.isEmpty) {
        await _settle();
      }
      final ha = sockets.last;
      ha.push({'type': 'auth_required'});
      await ha.next('auth');
      ha.push({'type': 'auth_ok'});
      final sub = await ha.next('subscribe_events');
      expect(ha.sent.where((m) => m['type'] == 'subscribe_entities'), isEmpty, reason: 'no doorbells to watch');
      ha.push({
        'id': sub['id'],
        'type': 'event',
        'event': {'event_type': 'dearth_doorbell', 'data': {'camera': 'camera.back_gate', 'name': 'Back gate'}},
      });
      await _settle();
      expect(rings.single.camera, 'camera.back_gate');
      expect(rings.single.name, 'Back gate');
    });

    test('a refused event subscription is reported, and the link stays up', () async {
      make().start();
      final ha = await connected();
      final sub = ha.sent.firstWhere((m) => m['type'] == 'subscribe_events');
      ha.push({'id': sub['id'], 'type': 'result', 'success': false, 'error': {'code': 'unauthorized', 'message': 'Unauthorized'}});
      await _settle();
      expect(statuses.last.phase, HaLinkPhase.connected);
      expect(statuses.last.message, contains('administrator'));
    });

    test('a refused token is reported and tried again later; a dropped socket reconnects and resubscribes', () async {
      make().start();
      while (sockets.isEmpty) {
        await _settle();
      }
      sockets.last.push({'type': 'auth_required'});
      await sockets.last.next('auth');
      sockets.last.push({'type': 'auth_invalid', 'message': 'Invalid access token or password'});
      await _settle();
      expect(statuses.where((s) => s.phase == HaLinkPhase.authFailed), isNotEmpty);
      expect(sockets.last.sent.where((m) => m['type'] == 'subscribe_events'), isEmpty);
      // authRetry (50 ms here) later it dials again.
      while (sockets.length < 2) {
        await _settle();
      }
      final second = await connected();
      await second.close();
      while (sockets.length < 3) {
        await _settle();
      }
      final third = await connected();
      expect(third.sent.where((m) => m['type'] == 'subscribe_events'), hasLength(1));
    });
  });

  test('FR-HA-03: REST: the entity list and a camera frame resized by HA', () async {
    final asked = <http.Request>[];
    final client = MockClient((req) async {
      asked.add(req);
      if (req.url.path == '/api/states') {
        return http.Response(
          jsonEncode([
            {'entity_id': 'event.front_door', 'state': 'unknown', 'attributes': {'friendly_name': 'Front door', 'device_class': 'doorbell'}},
            {'entity_id': 'camera.front', 'state': 'idle', 'attributes': {'friendly_name': 'Front camera'}},
          ]),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (req.url.path == '/api/camera_proxy/camera.front') return http.Response.bytes([0xff, 0xd8, 0xff], 200, headers: {'content-type': 'image/jpeg'});
      return http.Response('', 404);
    });
    final rest = HomeAssistantRest(Fetcher(client: client), base: Uri.parse('http://ha.test:8123'), token: 'tok');
    final states = await rest.states();
    expect(states.map((e) => e.id), ['event.front_door', 'camera.front']);
    expect(states.first.deviceClass, 'doorbell');
    expect(states.first.name, 'Front door');
    final frame = await rest.snapshot('camera.front', width: 640);
    expect(frame.bytes, [0xff, 0xd8, 0xff]);
    expect(frame.type, 'image/jpeg');
    expect(asked.last.url.queryParameters['width'], '640');
    expect(asked.every((r) => r.headers['Authorization'] == 'Bearer tok'), isTrue);
  });

  test('FR-HA-03/SEC-5: camera snapshots reject HTML/SVG and use a sniffed raster type', () async {
    late http.Response answer;
    final rest = HomeAssistantRest(
      Fetcher(client: MockClient((req) async => answer)),
      base: Uri.parse('http://ha.test:8123'),
      token: 'tok',
    );
    answer = http.Response('<html><script>alert(1)</script></html>', 200, headers: {'content-type': 'text/html'});
    await expectLater(rest.snapshot('camera.front'), throwsA(isA<ProviderException>()));
    answer = http.Response('<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)"/>', 200, headers: {'content-type': 'image/svg+xml'});
    await expectLater(rest.snapshot('camera.front'), throwsA(isA<ProviderException>()));
    // A raster image is served as its sniffed type, never the declared one.
    answer = http.Response.bytes([0xFF, 0xD8, 0xFF, 0xE0], 200, headers: {'content-type': 'text/html'});
    final frame = await rest.snapshot('camera.front');
    expect(frame.type, 'image/jpeg');
  });
}
