import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

const _admin = {'x-dearth-admin': 'test-admin', 'content-type': 'application/json'};

class _Device {
  _Device(this.hub, this.token, this.deviceId);
  final DearthHub hub;
  final String token;
  final String deviceId;
  late WebSocketChannel ws;
  final messages = StreamController<SyncMessage>.broadcast();
  final closed = Completer<void>();
  int? closeCode;
  int seq = 0;
  final clock = HlcClock('dev');

  Future<WelcomeMsg> connect() async {
    ws = WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:${hub.port}/api/sync'));
    ws.stream.listen(
      (f) {
        final m = SyncMessage.decode(f as String);
        if (m is OpsMsg) seq = m.upTo;
        messages.add(m);
      },
      onDone: () {
        closeCode = ws.closeCode;
        if (!closed.isCompleted) closed.complete();
      },
      onError: (Object _) {
        if (!closed.isCompleted) closed.complete();
      },
      cancelOnError: true,
    );
    final welcome = messages.stream.firstWhere((m) => m is WelcomeMsg || m is ErrorMsg);
    ws.sink.add(HelloMsg(token: token, since: seq).encode());
    final w = await welcome.timeout(const Duration(seconds: 5));
    if (w is ErrorMsg) throw StateError('hello rejected: ${w.code}');
    return w as WelcomeMsg;
  }

  Future<AckMsg> push(List<Op> ops) async {
    final ack = messages.stream.firstWhere((m) => m is AckMsg).timeout(const Duration(seconds: 5));
    ws.sink.add(PushMsg(batch: newId(), ops: ops).encode());
    return await ack as AckMsg;
  }

  Future<PongMsg> ping() async {
    final pong = messages.stream.firstWhere((m) => m is PongMsg).timeout(const Duration(seconds: 5));
    ws.sink.add(const PingMsg().encode());
    return await pong as PongMsg;
  }

  Op op(String table, String id, Map<String, Object?> fields) =>
      Op(id: newId(), table: table, rowId: id, kind: OpKind.upsert, fields: fields, hlc: clock.tick().pack());

  Future<void> close() async {
    await ws.sink.close();
    await messages.close();
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late DearthHub hub;

  Future<Map<String, Object?>> postJson(String path, Map<String, Object?> body, {Map<String, String> headers = _admin}) async {
    final r = await http.post(Uri.parse('http://127.0.0.1:${hub.port}$path'), headers: headers, body: jsonEncode(body));
    expect(r.statusCode, lessThan(300), reason: '$path → ${r.statusCode} ${r.body}');
    return jsonDecode(r.body) as Map<String, Object?>;
  }

  Future<(String token, String id)> pair(String name) async {
    final enroll = await postJson('/api/admin/enroll', {'name': name, 'role': DeviceRole.kitchen});
    final claimed = await postJson('/api/pair/claim', {'code': enroll['code'], 'platform': 'test'}, headers: const {'content-type': 'application/json'});
    return (claimed['token']! as String, claimed['deviceId']! as String);
  }

  Future<void> eventually(FutureOr<bool> Function() check) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!await check()) {
      if (DateTime.now().isAfter(deadline)) fail('Timed out waiting for condition');
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-ws-limits-test');
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', adminPassword: 'test-admin', jobsEnabled: false, fakeProviders: true),
      inMemory: true,
    );
  });

  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  test('finding 8: an oversized pre-Hello WebSocket frame closes the connection before decode and other sessions keep working', () async {
    final (token, id) = await pair('Kitchen');
    final legit = _Device(hub, token, id);
    addTearDown(legit.close);
    await legit.connect();

    final attack = WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:${hub.port}/api/sync'));
    final attackClosed = Completer<void>();
    final received = <Object?>[];
    attack.stream.listen(
      received.add,
      onDone: () {
        if (!attackClosed.isCompleted) attackClosed.complete();
      },
      onError: (Object _) {
        if (!attackClosed.isCompleted) attackClosed.complete();
      },
      cancelOnError: true,
    );
    await attack.ready;
    attack.sink.add('x' * (maxWsFrameBytes + 1));
    await attackClosed.future.timeout(const Duration(seconds: 10));
    expect(received, isEmpty, reason: 'the oversized frame is rejected before any decode or error response');
    expect(hub.context.connections.isOnline(id), isTrue, reason: 'other sessions keep working');

    final ack = await legit.push([legit.op('lists', 'l1', {'title': 'Groceries'})]);
    expect(ack.accepted, hasLength(1));
    expect((await hub.context.kernel.store.readRow('lists', 'l1'))?['title'], 'Groceries');
    expect(await legit.ping(), isA<PongMsg>());
  });

  test('finding 8: oversized push ops and fields are rejected before the kernel runs', () async {
    final (token, id) = await pair('Kitchen');
    final d = _Device(hub, token, id);
    addTearDown(d.close);
    await d.connect();
    final seqBefore = await hub.context.kernel.maxSeq();

    final fieldAck = await d.push([d.op('lists', 'big', {'title': 'x' * (maxPushFieldBytes + 1)})]);
    expect(fieldAck.accepted, isEmpty);
    expect(fieldAck.rejected.single.reason, 'too_large');
    expect(await hub.context.kernel.maxSeq(), seqBefore);
    expect(await hub.context.kernel.store.readRow('lists', 'big'), isNull, reason: 'the oversized op never reaches kernel validation');
    expect(await d.ping(), isA<PongMsg>(), reason: 'the connection stays usable for legitimate pushes');

    final tooMany = [for (var i = 0; i <= maxPushOps; i++) d.op('lists', 'l$i', {'title': 'x'})];
    final batchAck = await d.push(tooMany);
    expect(batchAck.accepted, isEmpty);
    expect(batchAck.rejected, hasLength(maxPushOps + 1));
    expect(batchAck.rejected.every((r) => r.reason == 'too_large'), isTrue);
    expect(await hub.context.kernel.maxSeq(), seqBefore);

    d.ws.sink.add('x' * (maxWsFrameBytes + 1));
    await d.closed.future.timeout(const Duration(seconds: 10));
    expect(d.closeCode, anyOf(1002, 1009));
    expect(await hub.context.kernel.maxSeq(), seqBefore);
  });

  test('finding 8: oversized telemetry is rejected and leaves the stored snapshot bounded', () async {
    final (token, id) = await pair('Kitchen');
    final d = _Device(hub, token, id);
    addTearDown(d.close);
    await d.connect();

    d.ws.sink.add(const TelemetryMsg({'app': '1.0', 'frames': 12}).encode());
    await eventually(() async => hub.context.connections.telemetry[id]?['app'] == '1.0');
    expect(await d.ping(), isA<PongMsg>());

    Future<ErrorMsg> rejectedTelemetry(TelemetryMsg msg) async {
      final error = d.messages.stream.firstWhere((m) => m is ErrorMsg).timeout(const Duration(seconds: 5));
      d.ws.sink.add(msg.encode());
      return await error as ErrorMsg;
    }

    final tooManyKeys = {for (var i = 0; i <= maxTelemetryKeys; i++) 'k$i': i};
    expect((await rejectedTelemetry(TelemetryMsg(tooManyKeys))).code, 'too_large');
    expect((await rejectedTelemetry(TelemetryMsg({'errors': ['x' * (maxTelemetryBytes + 1)]}))).code, 'too_large');

    expect(await d.ping(), isA<PongMsg>(), reason: 'rejected telemetry does not drop the device');
    final stored = hub.context.connections.telemetry[id]!;
    expect(stored['app'], '1.0', reason: 'the oversized frames did not replace the last good snapshot');
    expect(stored['receivedMs'], isA<int>());
    expect(jsonEncode(stored).length, lessThanOrEqualTo(maxTelemetryBytes));
  });
}
