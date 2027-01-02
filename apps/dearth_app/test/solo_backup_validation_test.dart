import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/core/solo/solo_backup.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Finding 8: malformed Solo backup headers must be refused locally before any
/// Hub call or onBeforeImport hook, so an empty restore cannot wipe fresh Solo
/// seeds or arm the PIN-reset gate.
void main() {
  test('finding 8: header-only/empty/missing-schema/missing-tables backups fail before Hub import or onBeforeImport', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-solo-backup-header-');
    addTearDown(() => dir.delete(recursive: true));
    var hubCalls = 0;
    final api = HubApi(
      Uri.parse('http://solo.test'),
      token: 't',
      client: MockClient((req) async {
        hubCalls++;
        return http.Response('{"error":"should not be called"}', 500, headers: {'content-type': 'application/json'});
      }),
    );
    addTearDown(api.close);

    String header(Map<String, Object?> export) => jsonEncode({
          'format': kSoloBackupFormat,
          'version': kSoloBackupVersion,
          'export': export,
        });
    final cases = <String, String>{
      'header-only': jsonEncode({'format': kSoloBackupFormat, 'version': kSoloBackupVersion}),
      'empty-export': header(const {}),
      'missing-schema': header({
        'tables': {
          'households': [
            {'id': Ids.household, 'name': 'The Parkers'},
          ],
        },
      }),
      'invalid-schema': header({
        'schema': '1',
        'tables': {
          'households': [
            {'id': Ids.household, 'name': 'The Parkers'},
          ],
        },
      }),
      'missing-tables': header({'schema': kSchemaMajor}),
      'invalid-tables': header({'schema': kSchemaMajor, 'tables': 'not a map'}),
      'empty-tables': header({'schema': kSchemaMajor, 'tables': <String, Object?>{}}),
      'empty-rows': header({
        'schema': kSchemaMajor,
        'tables': {'households': <Object?>[]},
      }),
    };
    var i = 0;
    for (final MapEntry(key: label, value: contents) in cases.entries) {
      final file = File('${dir.path}/case-${i++}.jsonl')..writeAsStringSync('$contents\n');
      var hookCalled = false;
      await expectLater(
        importSoloBackup(api, file, onBeforeImport: () async => hookCalled = true),
        throwsFormatException,
        reason: label,
      );
      expect(hookCalled, isFalse, reason: '$label must not arm the PIN reset / import hook');
      expect(hubCalls, 0, reason: '$label must be rejected before any Hub call');
    }
  });
}
