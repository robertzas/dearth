import 'package:dearth_app/features/kids/kids_data.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// SEC-1/SEC-3: the app's profile-id helper strips the Hub proof suffix just
/// like `Op.actorProfileId`, so approvals/redemptions/notes never persist it.
void main() {
  test('SEC-3: actorProfileId strips the proof suffix', () {
    expect(actorProfileId('profile:abc#sig'), 'abc');
    expect(actorProfileId('profile:abc'), 'abc');
    expect(actorProfileId('person:abc'), isNull);
    expect(actorProfileId(null), isNull);
    expect(profileIdFromActor('profile:abc#sig'), 'abc');
  });
}
