import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

Future<void> _until(FutureOr<bool> Function() done) async {
  final watch = Stopwatch()..start();
  while (!await done()) {
    if (watch.elapsed > const Duration(seconds: 5)) fail('it never happened');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _TrackedChannel implements HaChannel {
  final _in = StreamController<String>();
  final sent = <String>[];
  bool closed = false;
  Completer<void>? closeStarted;
  Completer<void>? closeHold;

  @override
  Stream<String> get messages => _in.stream;

  @override
  void send(String frame) => sent.add(frame);

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    final started = closeStarted;
    if (started != null && !started.isCompleted) started.complete();
    final hold = closeHold;
    if (hold != null) await hold.future;
    unawaited(_in.close());
  }

  void push(Object m) {
    if (!_in.isClosed) _in.add(jsonEncode(m));
  }
}

class _InterceptingIntegrations extends Integrations {
  _InterceptingIntegrations({
    required super.kernel,
    required super.vault,
    required super.config,
    required super.fetcher,
    required super.jobs,
  });

  final entered = Completer<void>();
  final release = Completer<void>();
  bool blockReport = false;
  bool failReport = false;
  int reports = 0;

  @override
  Future<void> report(String name, {required bool ok, String? message, Map<String, Object?> extra = const {}}) async {
    if (name == 'homeAssistant') {
      reports++;
      if (!entered.isCompleted) entered.complete();
      if (blockReport) await release.future;
      if (failReport) throw StateError('report failed');
    }
    await super.report(name, ok: ok, message: message, extra: extra);
  }
}

class _BlockingKernel extends HubKernel {
  _BlockingKernel(super.db);
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> upsertChanged(String table, String id, Map<String, Object?> fields) async {
    if (!entered.isCompleted) entered.complete();
    await release.future;
    return super.upsertChanged(table, id, fields);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late DearthHub hub;
  late Directory dir;
  late List<_TrackedChannel> channels;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-ha-lifecycle-test');
    channels = [];
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', adminPassword: 'test-admin', jobsEnabled: false),
      inMemory: true,
      listen: false,
      fetcher: Fetcher(client: MockClient((_) async => http.Response('', 204)), maxRetries: 0, sleep: (_) async {}),
      haConnect: (uri) async {
        final c = _TrackedChannel();
        channels.add(c);
        return c;
      },
    );
  });

  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  test('FR-HA-03/M4: concurrent restarts keep one live link, ignore stale callbacks and stop closes every channel', () async {
    final svc = hub.context.homeAssistant;
    await svc.update({'url': 'http://ha.test:8123', 'token': 'ha-token', 'doorbells': <String>[]});
    await _until(() => channels.isNotEmpty);
    final first = channels.single;
    first.push({'type': 'auth_required'});
    await _until(() => first.sent.any((f) => f.contains('"auth"')));
    first.push({'type': 'auth_ok'});
    await _until(() => svc.status.phase == HaLinkPhase.connected);

    // Hold the first link's close so a frame from it arrives after the restart
    // has already moved on to a new generation.
    final hold = Completer<void>();
    final closeStarted = Completer<void>();
    first
      ..closeHold = hold
      ..closeStarted = closeStarted;
    final restarting = svc.restart();
    await closeStarted.future.timeout(const Duration(seconds: 5));
    first.push({'id': 2, 'type': 'result', 'success': false, 'error': {'code': 'unauthorized', 'message': 'Stale old link'}});
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(svc.status.phase, HaLinkPhase.connected);
    expect(svc.status.message, isNull, reason: 'a stale link cannot publish a status');
    hold.complete();
    await restarting.timeout(const Duration(seconds: 5));

    await Future.wait([svc.restart(), svc.restart()]);
    await _until(() => channels.length >= 4);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(channels.where((c) => !c.closed).length, 1, reason: 'older links are closed by the serialized restarts');
    await svc.stop();
    expect(channels.every((c) => c.closed), isTrue, reason: 'stop closes every channel ever opened');
  });

  test('FR-HA-03/M4: stop waits for an in-flight status publish before returning', () async {
    final ints = _InterceptingIntegrations(
      kernel: hub.context.kernel,
      vault: hub.context.vault,
      config: hub.context.config,
      fetcher: hub.context.fetcher,
      jobs: hub.context.jobs,
    )..blockReport = true;
    final opened = <_TrackedChannel>[];
    final svc = HomeAssistantService(ints, hub.context.connections, connect: (uri) async {
      final c = _TrackedChannel();
      opened.add(c);
      return c;
    });
    addTearDown(svc.stop);
    await ints.vault.putJson(SecretIds.homeAssistant, {'url': 'http://ha.test:8123', 'token': 'ha-token'});
    await svc.start();
    await _until(() => opened.isNotEmpty);
    final ha = opened.single;
    ha.push({'type': 'auth_required'});
    await _until(() => ha.sent.any((f) => f.contains('"auth"')));
    ha.push({'type': 'auth_ok'});
    await ints.entered.future.timeout(const Duration(seconds: 5));

    var stopped = false;
    final stopping = svc.stop().then((_) => stopped = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(stopped, isFalse, reason: 'stop waits for the queued status report');
    expect(ha.closed, isTrue, reason: 'the link itself is already stopped');
    ints.release.complete();
    await stopping.timeout(const Duration(seconds: 5));
    expect(stopped, isTrue);
    expect(ints.reports, 1);
  });

  test('FR-HA-03/M4: an error in a link callback is logged, not left unhandled', () async {
    final ints = _InterceptingIntegrations(
      kernel: hub.context.kernel,
      vault: hub.context.vault,
      config: hub.context.config,
      fetcher: hub.context.fetcher,
      jobs: hub.context.jobs,
    )..failReport = true;
    final opened = <_TrackedChannel>[];
    final svc = HomeAssistantService(ints, hub.context.connections, connect: (uri) async {
      final c = _TrackedChannel();
      opened.add(c);
      return c;
    });
    addTearDown(svc.stop);
    await ints.vault.putJson(SecretIds.homeAssistant, {'url': 'http://ha.test:8123', 'token': 'ha-token'});
    await svc.start();
    await _until(() => opened.isNotEmpty);
    final ha = opened.single;
    ha.push({'type': 'auth_required'});
    await _until(() => ha.sent.any((f) => f.contains('"auth"')));
    ha.push({'type': 'auth_ok'});
    await ints.entered.future.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await svc.stop().timeout(const Duration(seconds: 5));
    expect(ha.closed, isTrue);
  });

  test('HUB-2/M4: flush waits for queued integration reports before shutdown', () async {
    final db = openHubDatabase(inMemory: true);
    addTearDown(db.close);
    final kernel = _BlockingKernel(db);
    final integrations = Integrations(
      kernel: kernel,
      vault: SecretVault(db, 'a' * 64),
      config: hub.context.config,
      fetcher: Fetcher(client: MockClient((_) async => http.Response('', 204)), maxRetries: 0, sleep: (_) async {}),
      jobs: JobStore(db),
    );
    final reported = integrations.report('test', ok: true, message: 'queued');
    await kernel.entered.future.timeout(const Duration(seconds: 5));
    var flushed = false;
    final flushing = integrations.flush().then((_) => flushed = true);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(flushed, isFalse, reason: 'flush waits for queued report writes, not only quota writes');
    kernel.release.complete();
    await reported.timeout(const Duration(seconds: 5));
    await flushing.timeout(const Duration(seconds: 5));
    expect(flushed, isTrue);
  });
}
