import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:flutter_test/flutter_test.dart';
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
}
