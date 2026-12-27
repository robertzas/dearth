import 'package:dearth_app/features/toybox/games/registry.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ARCH-9: every catalog game has a builder, and no builder is stale', () {
    expect(kGameBuilders.keys.toSet(), kGames.map((g) => g.id).toSet());
  });
}
