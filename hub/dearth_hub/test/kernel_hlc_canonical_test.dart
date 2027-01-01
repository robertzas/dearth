import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Finding 2: Hub accept/decode must reject non-canonical HLCs instead of
/// ACKing a write that lexical LWW can drop, and restore must canonicalize
/// exported clocks before later LWW comparisons.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late int now;
  late DearthDb db;
  late HubKernel kernel;

  const kitchen = DeviceIdentity(deviceId: 'd-kitchen', role: DeviceRole.kitchen, admin: false);

  setUp(() {
    now = DateTime.utc(2026, 12, 27, 12).millisecondsSinceEpoch;
    db = DearthDb(NativeDatabase.memory());
    kernel = HubKernel(db, wallClock: () => now);
  });
  tearDown(() => db.close());

  Op op(String table, String id, Map<String, Object?> fields, String hlc, {OpKind kind = OpKind.upsert}) =>
      Op(id: newId(), table: table, rowId: id, kind: kind, fields: fields, hlc: hlc);

  test('finding 2: rejects uppercase/mixed-case/negative HLCs and later canonical writes are not lost', () async {
    final good = const Hlc(1000, 0, 'a').pack();
    final newer = const Hlc(2000, 0, 'a').pack();
    final bad = [
      good.replaceFirst('3e8', '3E8'),
      const Hlc(1000, 0x0a, 'a').pack().replaceFirst('000a', '000A'),
      '-00000000001-0000-dev',
      '000000000000-001-dev',
    ];
    final (accepted, rejected) = await kernel.accept(kitchen, [
      for (var i = 0; i < bad.length; i++) op('notes', 'n$i', {'body': 'bad'}, bad[i]),
    ]);
    expect(accepted, isEmpty);
    expect(rejected.map((r) => r.reason), List.filled(bad.length, 'bad_hlc'));
    for (var i = 0; i < bad.length; i++) {
      expect(await kernel.store.readRow('notes', 'n$i'), isNull, reason: 'bad HLC op writes nothing');
    }
    expect(await kernel.maxSeq(), 0, reason: 'nothing reaches the log');

    // The mixed-case write never reached the Hub; the later canonical write is
    // accepted and wins normally (not silently lost to a malformed clock).
    final (ok, refused) = await kernel.accept(kitchen, [
      op('notes', 'n1', {'body': 'canonical newer'}, newer),
    ]);
    expect(refused, isEmpty);
    expect(ok, hasLength(1));
    expect((await kernel.store.readRow('notes', 'n1'))!['body'], 'canonical newer');
  });

  test('finding 2: canonical op decoding rejects non-canonical HLC in stored log rows', () async {
    final raw = Op(
      id: 'bad-decode',
      table: 'notes',
      rowId: 'n1',
      kind: OpKind.upsert,
      fields: const {'body': 'x'},
      hlc: const Hlc(1000, 10, 'dev').pack().replaceFirst('000a', '000A'),
    ).toJson();
    expect(() => Op.fromJson(raw), throwsFormatException);
  });

  test('finding 2: restore canonicalizes exported clocks so a stale canonical op cannot beat a normalized newer one', () async {
    // Backup row at HLC(15,0,'src') written in a non-canonical uppercase form.
    final upperNewer = const Hlc(15, 0, 'src').pack().replaceFirst('000f', '000F');
    final backup = {
      'schema': kSchemaMajor,
      'restore': true,
      'tables': {
        'notes': [
          {
            'id': 'n1',
            'body': 'backup newer',
            'sync_hlc': upperNewer,
            'sync_clock': jsonEncode({'body': upperNewer}),
          },
        ],
      },
    };
    await kernel.importSnapshot(backup, restore: true);
    final row = await kernel.store.readRow('notes', 'n1');
    expect(row!['sync_hlc'], const Hlc(15, 0, 'src').pack());
    expect(decodeClock(row['sync_clock']! as String)['body'], const Hlc(15, 0, 'src').pack());

    // A stale op at numeric 10 is lexically greater than uppercase '...F' but
    // smaller than canonical '...f'; canonicalizing restore keeps it losing.
    final (accepted, rejected) = await kernel.accept(kitchen, [
      op('notes', 'n1', {'body': 'stale'}, const Hlc(10, 0, 'dev').pack()),
    ]);
    expect(rejected, isEmpty);
    expect(accepted, hasLength(1));
    expect((await kernel.store.readRow('notes', 'n1'))!['body'], 'backup newer');

    // A canonical newer op beats the restored clock.
    final (accepted2, rejected2) = await kernel.accept(kitchen, [
      op('notes', 'n1', {'body': 'even newer'}, const Hlc(20, 0, 'dev').pack()),
    ]);
    expect(rejected2, isEmpty);
    expect(accepted2, hasLength(1));
    expect((await kernel.store.readRow('notes', 'n1'))!['body'], 'even newer');
  });
}
