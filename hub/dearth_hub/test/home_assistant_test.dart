import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

const _admin = {'x-dearth-admin': 'test-admin', 'content-type': 'application/json'};

/// Home Assistant's end of the Hub's WebSocket.
class FakeHa implements HaChannel {
  final _in = StreamController<String>();
  final sent = <Map<String, Object?>>[];
  final _sent = StreamController<Map<String, Object?>>.broadcast();

  @override
  Stream<String> get messages => _in.stream;

  @override
  void send(String frame) {
    final m = jsonDecode(frame) as Map<String, Object?>;
    sent.add(m);
    _sent.add(m);
  }

  @override
  Future<void> close() async => unawaited(_in.close());

  void push(Object m) => _in.add(jsonEncode(m));

  Future<Map<String, Object?>> next(String type) => sent.any((m) => m['type'] == type)
      ? Future.value(sent.lastWhere((m) => m['type'] == type))
      : _sent.stream.firstWhere((m) => m['type'] == type).timeout(const Duration(seconds: 3));
}

/// A display on the Hub's sync socket, keeping what came on the doorbell channel.
class Display {
  Display(this.port, this.token);
  final int port;
  final String token;
  late WebSocketChannel ws;
  final doorbell = <Map<String, Object?>>[];
  final _doorbell = StreamController<Map<String, Object?>>.broadcast();

  Future<void> connect() async {
    ws = WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:$port/api/sync'));
    final welcome = Completer<void>();
    ws.stream.listen((f) {
      final m = SyncMessage.decode(f as String);
      if (m is WelcomeMsg && !welcome.isCompleted) welcome.complete();
      if (m is EphemeralMsg && m.channel == kDoorbellChannel) {
        doorbell.add(m.data);
        _doorbell.add(m.data);
      }
    });
    ws.sink.add(HelloMsg(token: token, since: 0).encode());
    await welcome.future.timeout(const Duration(seconds: 5));
  }

  Future<Map<String, Object?>> nextRing() => _doorbell.stream.first.timeout(const Duration(seconds: 3));

  Future<void> close() => ws.sink.close();
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late DearthHub hub;
  late Directory dir;
  late List<FakeHa> sockets;
  late List<Uri> dialed;
  late List<http.Request> haRequests;
  late Map<String, http.Response> haOverrides;

  Uri u(String path) => Uri.parse('http://127.0.0.1:${hub.port}$path');
  Future<Map<String, Object?>> send(String method, String path, {Object? body, Map<String, String> headers = _admin}) async {
    final req = http.Request(method, u(path))..headers.addAll(headers);
    if (body != null) req.body = jsonEncode(body);
    final res = await http.Response.fromStream(await req.send());
    expect(res.statusCode, lessThan(300), reason: '$method $path → ${res.statusCode} ${res.body}');
    return jsonDecode(res.body) as Map<String, Object?>;
  }

  Future<String> pair(String name, String role) async {
    final enroll = await send('POST', '/api/admin/enroll', body: {'name': name, 'role': role});
    final claimed = await send('POST', '/api/pair/claim', body: {'code': enroll['code'], 'platform': 'test'}, headers: const {'content-type': 'application/json'});
    return claimed['token']! as String;
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-ha-test');
    sockets = [];
    dialed = [];
    haRequests = [];
    haOverrides = {};
    final ha = MockClient((req) async {
      haRequests.add(req);
      if (req.headers['Authorization'] != 'Bearer ha-token') return http.Response('', 401);
      switch (req.url.path) {
        case '/api/states':
          return http.Response(
            jsonEncode([
              {'entity_id': 'event.front_door', 'state': 'unknown', 'attributes': {'friendly_name': 'Front door', 'device_class': 'doorbell'}},
              {'entity_id': 'binary_sensor.kitchen_window', 'state': 'off', 'attributes': {'friendly_name': 'Kitchen window', 'device_class': 'window'}},
              {'entity_id': 'camera.front', 'state': 'idle', 'attributes': {'friendly_name': 'Front camera'}},
              {'entity_id': 'camera.back_gate', 'state': 'idle', 'attributes': {'friendly_name': 'Back gate'}},
            ]),
            200,
            headers: {'content-type': 'application/json'},
          );
        case '/api/camera_proxy/camera.front' || '/api/camera_proxy/camera.back_gate':
          return haOverrides[req.url.path] ?? http.Response.bytes([0xff, 0xd8, 0xff, 0xe0], 200, headers: {'content-type': 'image/jpeg'});
      }
      return http.Response('', 404);
    });
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', adminPassword: 'test-admin', jobsEnabled: false),
      inMemory: true,
      fetcher: Fetcher(client: ha, maxRetries: 0),
      haConnect: (uri) async {
        dialed.add(uri);
        final s = FakeHa();
        sockets.add(s);
        return s;
      },
    );
  });

  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  /// Saves the settings, then answers the Hub's handshake.
  Future<FakeHa> setUpHa() async {
    await send('PUT', '/api/admin/integrations/homeAssistant', body: {
      'url': 'ha.test:8123',
      'token': 'ha-token',
      'doorbells': ['event.front_door'],
      'camera': 'camera.front',
    });
    while (sockets.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final ha = sockets.last;
    ha.push({'type': 'auth_required'});
    expect((await ha.next('auth'))['access_token'], 'ha-token');
    ha.push({'type': 'auth_ok'});
    await ha.next('subscribe_entities');
    return ha;
  }

  test('FR-HA-03: the token stays on the Hub; Settings sees the address, the doorbells, the camera and the link', () async {
    await setUpHa();
    expect(dialed.single.toString(), 'ws://ha.test:8123/api/websocket');
    final r = await send('GET', '/api/admin/integrations');
    final ha = r['homeAssistant']! as Map<String, Object?>;
    expect(ha['url'], 'http://ha.test:8123');
    expect(ha['hasToken'], isTrue);
    expect(ha['doorbells'], ['event.front_door']);
    expect(ha['camera'], 'camera.front');
    expect((ha['status']! as Map)['phase'], 'connected');
    expect(jsonEncode(r), isNot(contains('ha-token')));

    final entities = await send('GET', '/api/admin/ha/entities');
    expect([for (final e in entities['doorbells']! as List) (e as Map)['id']], ['event.front_door'], reason: 'a kitchen window is no doorbell');
    expect([for (final e in entities['cameras']! as List) (e as Map)['id']], ['camera.back_gate', 'camera.front']);

    final bad = await http.put(u('/api/admin/integrations/homeAssistant'), headers: _admin, body: jsonEncode({'doorbells': ['front door']}));
    expect(bad.statusCode, 400);
  });

  test('FR-HA-03/SEC-17: a press rings every grown-up display, not the kid room or custom least-privilege, its camera opens to them, and Dismiss clears it everywhere', () async {
    final kitchen = Display(hub.port, await pair('Kitchen', DeviceRole.kitchen));
    final hall = Display(hub.port, await pair('Hall', DeviceRole.entry));
    final kidToken = await pair('Playroom', DeviceRole.kidRoom);
    final playroom = Display(hub.port, kidToken);
    final customToken = await pair('Legacy kiosk', DeviceRole.kitchen);
    final customId = (await hub.context.auth.deviceForToken(customToken))!.deviceId;
    // `custom` is a legacy least-privilege role, not assignable through the
    // pairing API; put an existing display into it directly for this test.
    await hub.context.kernel.db.customStatement('UPDATE device_auths SET role = ? WHERE device_id = ?', [DeviceRole.custom, customId]);
    final legacy = Display(hub.port, customToken);
    final personal = Display(hub.port, await pair('Mum phone', DeviceRole.personal));
    await Future.wait([kitchen.connect(), hall.connect(), playroom.connect(), legacy.connect(), personal.connect()]);
    final ha = await setUpHa();
    final id = ha.sent.firstWhere((m) => m['type'] == 'subscribe_entities')['id'];
    ha.push({'id': id, 'type': 'event', 'event': {'a': {'event.front_door': {'s': 'unknown', 'a': {'friendly_name': 'Front door'}}}}});
    final ringing = kitchen.nextRing();
    ha.push({'id': id, 'type': 'event', 'event': {'c': {'event.front_door': {'+': {'s': '2026-12-09T18:00:00.000+00:00'}}}}});
    final ring = await ringing;
    expect(ring['name'], 'Front door');
    expect(ring['camera'], 'camera.front');
    expect(ring['entity'], 'event.front_door');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(hall.doorbell.single['id'], ring['id']);
    expect(personal.doorbell.single['id'], ring['id']);
    expect(playroom.doorbell, isEmpty, reason: 'a child asleep in the kid room needs no doorbell');
    expect(legacy.doorbell, isEmpty, reason: 'custom is least-privilege like the kid room');

    // A second press within seconds is the same visitor.
    ha.push({'id': id, 'type': 'event', 'event': {'c': {'event.front_door': {'+': {'s': '2026-12-09T18:00:03.000+00:00'}}}}});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(kitchen.doorbell, hasLength(1));

    // The camera, resized by HA, for displays; not for the kid room, not other cameras.
    final frame = await http.get(u('/api/ha/camera/camera.front?w=800&t=${kitchen.token}'));
    expect(frame.statusCode, 200);
    expect(frame.headers['content-type'], 'image/jpeg');
    expect(frame.bodyBytes, [0xff, 0xd8, 0xff, 0xe0]);
    expect(haRequests.last.url.queryParameters['width'], '800');
    final again = await http.get(u('/api/ha/camera/camera.front?w=800'), headers: {'authorization': 'Bearer ${hall.token}'});
    expect(again.statusCode, 200);
    expect(haRequests.where((r) => r.url.path.startsWith('/api/camera_proxy')), hasLength(1), reason: 'two displays at once share one frame from HA');
    expect((await http.get(u('/api/ha/camera/camera.back_gate'), headers: {'authorization': 'Bearer ${kitchen.token}'})).statusCode, 403);
    expect((await http.get(u('/api/ha/camera/camera.front'), headers: {'authorization': 'Bearer $kidToken'})).statusCode, 403);

    final cleared = hall.nextRing();
    await send('POST', '/api/ha/doorbell/dismiss', body: {'id': ring['id']}, headers: {'authorization': 'Bearer ${kitchen.token}', 'content-type': 'application/json'});
    expect(await cleared, {'id': ring['id'], 'dismissed': true});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(personal.doorbell.last, {'id': ring['id'], 'dismissed': true});
    expect(playroom.doorbell, isEmpty, reason: 'kid room receives no doorbell or dismissal');
    expect(legacy.doorbell, isEmpty, reason: 'custom receives no doorbell or dismissal');

    // An automation's event names another camera, which opens while it rings.
    final sub = ha.sent.firstWhere((m) => m['type'] == 'subscribe_events');
    final gate = kitchen.nextRing();
    ha.push({'id': sub['id'], 'type': 'event', 'event': {'event_type': 'dearth_doorbell', 'data': {'camera': 'camera.back_gate', 'name': 'Back gate'}}});
    final gateRing = await gate;
    expect(gateRing['name'], 'Back gate');
    expect(gateRing['camera'], 'camera.back_gate');
    expect((await http.get(u('/api/ha/camera/camera.back_gate'), headers: {'authorization': 'Bearer ${kitchen.token}'})).statusCode, 200);

    await Future.wait([kitchen.close(), hall.close(), playroom.close(), legacy.close(), personal.close()]);
  });

  test('SEC-5: the camera proxy refuses HTML/SVG frames instead of serving them inline', () async {
    final kitchen = Display(hub.port, await pair('Kitchen', DeviceRole.kitchen));
    await setUpHa();
    for (final (type, body) in [
      ('text/html', '<html><script>alert(1)</script></html>'),
      ('image/svg+xml', '<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)"/>'),
    ]) {
      haOverrides['/api/camera_proxy/camera.front'] = http.Response(body, 200, headers: {'content-type': type});
      final res = await http.get(u('/api/ha/camera/camera.front'), headers: {'authorization': 'Bearer ${kitchen.token}'});
      expect(res.statusCode, 502, reason: '$type: ${res.body}');
      expect(res.headers['content-type'], startsWith('application/json'));
      expect(res.body, isNot(contains('<script>')));
      expect(res.body, isNot(contains('<svg')));
      // The service caches failed frames cleanly, so the next probe fetches again.
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  });

  test('FR-HA-03: “Ring it now” shows the popup without a press', () async {
    final kitchen = Display(hub.port, await pair('Kitchen', DeviceRole.kitchen));
    await kitchen.connect();
    await setUpHa();
    final ringing = kitchen.nextRing();
    await send('POST', '/api/admin/ha/ring');
    final ring = await ringing;
    expect(ring['name'], 'Test ring');
    expect(ring['camera'], 'camera.front');
    await kitchen.close();
  });

  test('FR-HA-03: removing the token stops the link', () async {
    final ha = await setUpHa();
    await send('PUT', '/api/admin/integrations/homeAssistant', body: {'token': ''});
    final r = await send('GET', '/api/admin/integrations');
    expect((r['homeAssistant']! as Map)['hasToken'], isFalse);
    expect(sockets, hasLength(1), reason: 'no new connection without a token');
    expect(ha.sent.where((m) => m['type'] == 'auth'), hasLength(1));
  });
}
