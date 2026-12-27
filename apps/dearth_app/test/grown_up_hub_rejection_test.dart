import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/core/sync/sync_client.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// SEC-1 end to end against a real Hub: a proof-less adult op is rejected and
/// rolled back by sync repair; the same op with a Hub-minted proof is accepted.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late DearthHub hub;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-grownup-sync-');
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, autoApprove: true, jobsEnabled: false),
      inMemory: true,
    );
  });

  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  Future<void> eventually(FutureOr<bool> Function() check, {String? reason}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!await check()) {
      if (DateTime.now().isAfter(deadline)) fail('Timed out waiting${reason == null ? '' : ' for $reason'}');
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  test('SEC-1: forged adult op is rejected and rolled back; proof-minted op is accepted', () async {
    await hub.context.kernel.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)});
    final pairingApi = HubApi(hub.url);
    final ticket = await pairingApi.startPairing(name: 'Kitchen', platform: 'test', role: DeviceRole.kitchen);
    final paired = await pairingApi.pairingStatus(ticket);
    expect(paired.approved, isTrue);
    pairingApi.close();

    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = SyncStore(db);
    final clock = HlcClock('kitchen');
    final outbox = <Op>[];
    final mutator = Mutator(
      store: store,
      clock: clock,
      role: DeviceRole.kitchen,
      deviceId: paired.deviceId,
      sink: (ops) async {
        outbox.addAll(ops);
        await db.batch((b) => b.insertAll(db.outbox, [
              for (final op in ops) OutboxCompanion.insert(opId: op.id, opJson: jsonEncode(op.toJson()), createdMs: 0),
            ]));
      },
    );
    final rejections = <Rejection>[];
    void onRejected(List<Rejection> r) => rejections.addAll(r);
    final api = HubApi(hub.url, token: paired.token);
    addTearDown(api.close);
    final client = SyncClient(
      db: db,
      store: store,
      clock: clock,
      api: api,
      token: paired.token!,
      appVersion: 'test',
      platform: 'test',
      onRejected: onRejected,
    );
    addTearDown(client.dispose);
    client.start();
    await eventually(() => client.state.phase == SyncPhase.live, reason: 'bootstrap');

    final forged = mutator.makeOp('chore_instances', 'ci1', {'status': ChoreStatus.approved}, actor: 'profile:p-mom');
    await mutator.commit([forged]);
    client.kick();
    await eventually(() => rejections.isNotEmpty, reason: 'Hub rejection');
    expect(rejections.single.reason, 'acl:approval_requires_adult');
    await eventually(() async => (await store.readRow('chore_instances', 'ci1')) == null, reason: 'rollback repair');
    expect(await hub.context.kernel.store.readRow('chore_instances', 'ci1'), isNull);

    final proof = AdultProof.sign('a' * 64, profileId: 'p-mom', deviceId: paired.deviceId!, untilMs: DateTime.now().millisecondsSinceEpoch + 60000);
    final valid = mutator.makeOp('chore_instances', 'ci2', {'status': ChoreStatus.approved}, actor: 'profile:p-mom#$proof');
    await mutator.commit([valid]);
    client.kick();
    await eventually(() async => (await hub.context.kernel.store.readRow('chore_instances', 'ci2'))?['status'] == ChoreStatus.approved, reason: 'accepted proof');
    expect((await store.readRow('chore_instances', 'ci2'))?['status'], ChoreStatus.approved);
    expect(outbox, hasLength(2));
  });
}
