import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:test/test.dart';

/// Finding 2: HLCs are compared as packed strings for LWW, so non-canonical
/// encodings (uppercase hex, negative millis/counter) must be rejected at
/// ingress and stored clocks normalized before comparison.
void main() {
  test('finding 2: canonical HLC parser rejects uppercase, mixed-case and negative encodings', () {
    final canonical = const Hlc(0x1a, 0x0b, 'node').pack();
    expect(Hlc.parseCanonical(canonical), const Hlc(0x1a, 0x0b, 'node'));
    expect(Hlc.tryParseCanonical(canonical), const Hlc(0x1a, 0x0b, 'node'));

    final bad = [
      canonical.replaceFirst('1a', '1A'),
      canonical.replaceFirst('000b', '000B'),
      canonical.replaceFirst('1a000b', '1A000B'),
      '-00000000001-0000-node',
      '000000000000-001-node',
      '0000000000000000-',
      'nonsense',
    ];
    for (final raw in bad) {
      expect(() => Hlc.parseCanonical(raw), throwsFormatException, reason: raw);
      expect(Hlc.tryParseCanonical(raw), isNull, reason: raw);
    }
  });

  test('finding 2: Op.fromJson rejects non-canonical HLCs and accepts canonical ones', () {
    final op = Op(id: 'o1', table: 'notes', rowId: 'n1', kind: OpKind.upsert, fields: const {'body': 'hi'}, hlc: const Hlc(1000, 3, 'dev').pack());
    expect(Op.fromJson(jsonDecode(jsonEncode(op.toJson())) as Map<String, Object?>).hlc, op.hlc);
    for (final bad in ['00000000000003E8-0003-dev', '-00000000001-0000-dev', '000000000000-001-dev']) {
      expect(() => Op.fromJson({...op.toJson(), 'h': bad}), throwsFormatException, reason: bad);
    }
  });

  test('finding 2: decodeClock canonicalizes stored HLCs before lexical LWW comparison', () {
    // 15 is the largest single-digit millis value; its uppercase encoding sorts
    // after the canonical encoding of 10, so a stale op would overwrite it if
    // the stored clock were compared raw.
    final olderUpper = const Hlc(15, 0, 'a').pack().replaceFirst('f', 'F');
    expect(() => Hlc.parseCanonical(olderUpper), throwsFormatException);
    final stored = decodeClock(jsonEncode({'title': olderUpper}));
    expect(stored['title'], const Hlc(15, 0, 'a').pack());

    final stale = mergeFields(clock: stored, fields: const {'title': 'stale'}, hlc: const Hlc(10, 0, 'b').pack());
    expect(stale.changed, isFalse, reason: 'canonical stale stamp loses to the normalized newer clock');

    // A canonical newer op beats an older canonical clock.
    final newer = mergeFields(clock: stored, fields: const {'title': 'newer'}, hlc: const Hlc(16, 0, 'a').pack());
    expect(newer.changes, {'title': 'newer'});
  });
}
