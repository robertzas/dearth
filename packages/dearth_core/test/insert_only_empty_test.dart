import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Finding 1: empty or unknown-only insertOnly ops must not create a ghost
/// append-only row whose sync_hlc blocks a later real insert (first writer
/// with the lowest HLC wins for append-only rows).
void main() {
  late DearthDb db;
  late SyncStore store;

  setUp(() {
    db = DearthDb(NativeDatabase.memory());
    store = SyncStore(db);
  });
  tearDown(() => db.close());

  String h(int ms, [String node = 'n']) => Hlc(ms, 0, node).pack();
  Op op(String rowId, Map<String, Object?> fields, String hlc, {OpKind kind = OpKind.insertOnly}) =>
      Op(id: newId(), table: 'ledger_entries', rowId: rowId, kind: kind, fields: fields, hlc: hlc);

  test('finding 1: empty/unknown-only insertOnly does not create a ghost row and a later valid insert wins', () async {
    final empty = op('l1', const {}, h(1, 'a'));
    final unknown = op('l1', const {'from_the_future': 7}, h(2, 'b'));
    await store.applyOps([empty, unknown]);
    expect(await store.readRow('ledger_entries', 'l1'), isNull, reason: 'no ghost row for empty/unknown-only inserts');
    expect(await store.readRow('ledger_entries', 'l1') ?? const {}, isEmpty);

    final valid = op('l1', const {'delta': 5, 'reason': 'chore'}, h(20, 'c'));
    expect(await store.applyOp(valid), isTrue);
    final row = await store.readRow('ledger_entries', 'l1');
    expect(row, isNotNull);
    expect(row!['delta'], 5);
    expect(row['sync_hlc'], h(20, 'c'), reason: 'the real insert owns the row, not the ignored ghost stamp');

    // The bulk path shares the same guard: an unknown-only op after the valid
    // insert must not replace or poison the row either.
    final db2 = DearthDb(NativeDatabase.memory());
    addTearDown(db2.close);
    final store2 = SyncStore(db2);
    await store2.applyOpsBulk([empty, unknown, valid]);
    final bulk = await store2.readRow('ledger_entries', 'l1');
    expect(bulk!['delta'], 5);
    expect(bulk['sync_hlc'], h(20, 'c'));
  });

  test('finding 1: Mutator refuses append-only insertOnly with no data fields', () {
    final mutator = Mutator(store: store, clock: HlcClock('dev'), sink: (_) async {});
    expect(() => mutator.makeOp('ledger_entries', 'l1', const {}, kind: OpKind.insertOnly), throwsStateError);
    expect(() => mutator.makeOp('ledger_entries', 'l1', const {'from_the_future': 1}, kind: OpKind.insertOnly), throwsArgumentError);
    expect(() => mutator.makeOp('game_events', 'g1', const {}, kind: OpKind.insertOnly), throwsStateError);
  });
}
