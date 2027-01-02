import 'package:dearth_core/dearth_core.dart';
import 'package:test/test.dart';

/// Finding 9: observing a remote HLC exactly on the drift boundary whose
/// counter overflows must not push the local clock past wall + maxDriftMs.
void main() {
  test('finding 9: boundary maxCounter overflow is rejected and the next Hub stamp is still accepted', () {
    var wall = 1000;
    final clock = HlcClock('n1', wallClock: () => wall, maxDriftMs: 1000);
    final boundary = wall + 1000;

    expect(
      () => clock.observe(Hlc(boundary, Hlc.maxCounter, 'x')),
      throwsA(isA<ClockDriftException>()),
    );
    expect(clock.last, const Hlc(0, 0, 'n1'), reason: 'the rejected stamp does not move the clock');

    // A normal Hub stamp inside the drift boundary is still accepted and the
    // next local tick stays at or below the boundary.
    clock.observe(Hlc(boundary, 0, 'hub'));
    final next = clock.tick();
    expect(next.millis, lessThanOrEqualTo(boundary));
    expect(next.compareTo(Hlc(boundary, 0, 'hub')), greaterThan(0));

    // Once the wall moves, the clock follows it normally again.
    wall = 2000;
    expect(clock.tick().millis, 2000);
  });
}
