import 'package:dearth_core/dearth_core.dart';
import 'package:test/test.dart';

/// Actor parsing shared by Op validation and app-stored profile references
/// (SEC-1, SEC-3): the Hub proof suffix must never reach a synced field.
void main() {
  test('SEC-1/SEC-3: profileIdFromActor strips the proof suffix', () {
    expect(profileIdFromActor('profile:abc#sig'), 'abc');
    expect(profileIdFromActor('profile:abc'), 'abc');
    expect(profileIdFromActor('profile:abc#sig#extra'), 'abc');
    expect(profileIdFromActor('profile:'), '');
    expect(profileIdFromActor('user:abc'), isNull);
    expect(profileIdFromActor(null), isNull);
  });

  test('SEC-1/SEC-3: Op.actorProfileId strips the proof while actorProof keeps it', () {
    const op = Op(id: 'o1', table: 'chore_instances', rowId: 'c1', kind: OpKind.upsert, fields: {}, hlc: 'h1', actor: 'profile:abc#payload.mac');
    expect(op.actorProfileId, 'abc');
    expect(op.actorProof, 'payload.mac');
    expect(op.actor, 'profile:abc#payload.mac', reason: 'the proof travels only in Op.actor');
    expect((op.toJson()['a'] as String), 'profile:abc#payload.mac');

    const noProof = Op(id: 'o2', table: 'notes', rowId: 'n1', kind: OpKind.upsert, fields: {}, hlc: 'h2', actor: 'profile:abc');
    expect(noProof.actorProfileId, 'abc');
    expect(noProof.actorProof, isNull);

    const plain = Op(id: 'o3', table: 'notes', rowId: 'n1', kind: OpKind.upsert, fields: {}, hlc: 'h3');
    expect(plain.actorProfileId, isNull);
    expect(plain.actorProof, isNull);
  });
}
