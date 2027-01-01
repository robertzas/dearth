import 'dart:async';
import 'dart:convert';

import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/features/onboarding/onboarding_screen.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

/// App-level flows on a native in-memory database (SPEC §16.1 app logic).
void main() {
  testWidgets('FR-SET-01: first run shows onboarding; the demo leads Home', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.boot(tester);
    await h.settle();
    expect(byId('screen.onboarding'), findsOneWidget);
    await tester.tap(byId('onboarding.demo'));
    await h.settle(30);
    expect(h.container.read(sessionProvider).isDemo, isTrue);
    expect(byId('screen.home'), findsOneWidget);
    expectNoFallbackText();
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §9.2: a device the Hub turned away says so once, and "Pair again" opens pairing filled in', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.boot(tester, overrides: [
      initialSessionProvider.overrideWithValue(
        const Session(mode: SessionMode.hub, hubUrl: 'http://10.0.1.20:8080', deviceId: 'd-hall', token: 'gone', role: 'entry', deviceName: 'Hall display'),
      ),
      // No socket in a widget test; the Hub's refusal is what's under test.
      syncClientProvider.overrideWithValue(null),
    ]);
    await h.settle();
    expect(byId('screen.unpaired'), findsNothing);
    h.container.read(hubUnpairedProvider.notifier).mark();
    await h.settle();
    expect(byId('screen.unpaired'), findsOneWidget);
    expectNoFallbackText();

    await tester.tap(byId('unpaired.pair'));
    await h.settle(10);
    final s = h.container.read(sessionProvider);
    expect(s.isReady, isFalse);
    expect(s.token, isNull, reason: 'the turned-away token is dropped');
    expect(s.hubUrl, 'http://10.0.1.20:8080');
    expect(byId('screen.onboarding'), findsOneWidget);
    String field(String id) => tester.widget<EditableText>(find.descendant(of: byId(id), matching: find.byType(EditableText))).controller.text;
    expect(field('onboarding.hub.url'), 'http://10.0.1.20:8080', reason: 'straight to the connect form, Hub filled in');
    expect(field('onboarding.name'), 'Hall display');
    expect(h.container.read(hubUnpairedProvider), isFalse, reason: 'a new session clears it');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('M7: cancelling pairing ignores a late approved status and keeps the local copy', (tester) async {
    final handle = tester.ensureSemantics();
    final held = Completer<void>();
    final client = MockClient((req) async {
      switch (req.url.path) {
        case '/api/health':
          return http.Response('{"ok":true}', 200, headers: {'content-type': 'application/json'});
        case '/api/pair/start':
          return http.Response(
            jsonEncode({'pairingId': 'pair-1', 'code': 'ABCD2345', 'secret': 's', 'approveUrl': 'http://hub.test/pair/ABCD2345'}),
            200,
            headers: {'content-type': 'application/json'},
          );
        case '/api/pair/status':
          await held.future;
          return http.Response(
            jsonEncode({'status': 'approved', 'token': 'new-token', 'deviceId': 'd-new', 'role': DeviceRole.kitchen}),
            200,
            headers: {'content-type': 'application/json'},
          );
        default:
          return http.Response('{}', 404);
      }
    });
    final h = await AppHarness.boot(tester, overrides: [
      onboardingHubApiProvider.overrideWithValue((base) => HubApi(base, client: client)),
    ]);
    await h.settle();
    await tester.runAsync(() => h.db.kvSet('onboarding.marker', 'keep'));
    await tester.tap(byId('onboarding.hub'));
    await h.settle(5);
    await tester.enterText(find.descendant(of: byId('onboarding.hub.url'), matching: find.byType(EditableText)), '10.0.1.20:8080');
    await tester.ensureVisible(byId('onboarding.connect'));
    await tester.tap(byId('onboarding.connect'));
    for (var i = 0; i < 100 && byId('onboarding.pair.code').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(byId('onboarding.pair.code'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await h.settle(5);
    expect(byId('onboarding.connect'), findsOneWidget);
    held.complete();
    await h.settle(30);
    expect(h.container.read(sessionProvider).isReady, isFalse);
    expect(h.container.read(sessionProvider).mode, SessionMode.none);
    expect(byId('screen.onboarding'), findsOneWidget);
    expect(await tester.runAsync(() => h.db.kvGet('onboarding.marker')), 'keep', reason: 'the late answer must not call pairedWith and wipe local data');
    await h.shutdown();
    handle.dispose();
  });
}
