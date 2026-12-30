import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;

/// Short-lived adult-unlock proofs minted by the Hub after verifying a PIN
/// (SEC-1). The proof is bound to one device and one adult profile and is
/// carried in `Op.actor` as `profile:<id>#<proof>`; the Hub verifies it in
/// the kernel instead of trusting a client-supplied actor string.
abstract final class AdultProof {
  /// Time an unlock opens the gate and lets the device create adult ops.
  static const ttl = Duration(minutes: 2);

  /// Delivery grace after [ttl] (SPEC §9.3): an op made while unlocked can
  /// wait in the offline outbox before syncing. The Hub accepts the proof for
  /// this long after minting; the device still locks its UI after [ttl].
  static const deliveryGrace = Duration(hours: 1);

  static String sign(String key, {required String profileId, required String deviceId, required int untilMs}) {
    final payload = base64Url.encode(utf8.encode(jsonEncode({'p': profileId, 'd': deviceId, 'u': untilMs}))).replaceAll('=', '');
    final mac = _mac(key, payload);
    return '$payload.$mac';
  }

  static ({String profileId, String deviceId, int untilMs})? verify(
    String key,
    String? proof, {
    required String deviceId,
    required String profileId,
    required int nowMs,
  }) {
    if (proof == null || proof.isEmpty) return null;
    final i = proof.indexOf('.');
    if (i <= 0 || i == proof.length - 1) return null;
    final payload = proof.substring(0, i);
    final mac = proof.substring(i + 1);
    final expected = _mac(key, payload);
    if (!_constantTimeEquals(mac, expected)) return null;
    final Map<String, Object?> j;
    try {
      j = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(payload)))) as Map<String, Object?>;
    } on Object {
      return null;
    }
    if (j['p'] != profileId || j['d'] != deviceId) return null;
    final until = (j['u'] as num?)?.toInt() ?? 0;
    if (until + deliveryGrace.inMilliseconds <= nowMs) return null;
    return (profileId: profileId, deviceId: deviceId, untilMs: until);
  }

  static String _mac(String key, String payload) {
    final h = crypto.Hmac(crypto.sha256, utf8.encode(key)).convert(utf8.encode(payload)).bytes;
    return base64Url.encode(h).replaceAll('=', '');
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  static String randomSecret() {
    final r = Random.secure();
    return base64Url.encode([for (var i = 0; i < 32; i++) r.nextInt(256)]).replaceAll('=', '');
  }
}
