import 'package:dearth_hub/src/api/http_utils.dart';
import 'package:dearth_hub/src/config.dart';
import 'package:test/test.dart';

/// SPEC §13.2: a Hub off the internet signs in to Google by the paste-back
/// flow; a placeholder public URL must not switch it off.
void main() {
  group('DEARTH_PUBLIC_URL', () {
    test('a placeholder counts as unset, with a warning', () {
      for (final raw in ['https://dearth.example.com', 'https://example.org/', 'https://hub.home.test', 'https://x.invalid', 'dearth.mydomain.com']) {
        final warnings = <String>[];
        expect(HubConfig.publicOrigin(raw, warn: warnings.add), isNull, reason: raw);
        expect(warnings.single, contains('paste-back'), reason: raw);
      }
    });

    test('a real address is kept, without its trailing slash', () {
      final warnings = <String>[];
      expect(HubConfig.publicOrigin('https://dearth.family-name.net/', warn: warnings.add), 'https://dearth.family-name.net');
      expect(HubConfig.publicOrigin(null, warn: warnings.add), isNull);
      expect(warnings, isEmpty);
    });
  });

  group('pastedRedirect', () {
    const state = 'Zx9_state';
    test('reads a whole redirect address', () {
      expect(pastedRedirect('http://localhost/dearth-oauth?state=$state&code=4%2F0AbC-d_e&scope=email%20openid'), {'state': state, 'code': '4/0AbC-d_e'});
    });

    test('forgives what copying off a phone does', () {
      expect(pastedRedirect('  localhost/dearth-oauth?state=$state&\ncode=4/0AbC  '), {'state': state, 'code': '4/0AbC'});
      expect(pastedRedirect('code=4/0AbC&state=$state'), {'code': '4/0AbC', 'state': state});
    });

    test('carries Google’s refusal', () {
      expect(pastedRedirect('http://localhost/dearth-oauth?error=access_denied&state=$state'), {'error': 'access_denied', 'state': state});
    });

    test('nothing useful in it', () {
      expect(pastedRedirect('This site can’t be reached'), isEmpty);
      expect(pastedRedirect('http://localhost/dearth-oauth?scope=x&prompt=consent'), isEmpty);
    });
  });
}
