import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _host(Widget child) => MaterialApp(
      theme: buildThemeData(DTheme(colors: DColors.light, scale: 1, displayClass: DisplayClass.wallL, policy: TierPolicy.of(PerfTier.t2))),
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  group('§11.8 toasts', () {
    late DToastController toasts;
    setUp(() => toasts = DToastController());

    Future<void> pumpHost(WidgetTester tester) => tester.pumpWidget(_host(DToastHost(controller: toasts, child: const SizedBox.expand())));
    List<String> shown() => [for (final d in toasts.items) d.message];

    testWidgets('they stack oldest first, and each leaves after its own time', (tester) async {
      await pumpHost(tester);
      toasts.show('Saved');
      toasts.show('Synced', duration: const Duration(seconds: 1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.getCenter(find.text('Saved')).dy, lessThan(tester.getCenter(find.text('Synced')).dy));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Synced'), findsNothing);
      expect(find.text('Saved'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('Saved'), findsNothing);
      toasts.dispose();
    });

    testWidgets('a fourth pushes out the oldest, whose timer goes with it', (tester) async {
      await pumpHost(tester);
      for (final m in ['1', '2', '3', '4']) {
        toasts.show(m);
        await tester.pump(const Duration(seconds: 1));
      }
      expect(shown(), ['2', '3', '4']);
      // The first one's four seconds are up now: nothing else goes with it.
      await tester.pump(const Duration(milliseconds: 500));
      expect(shown(), ['2', '3', '4']);
      await tester.pump(const Duration(milliseconds: 600));
      expect(shown(), ['3', '4']);
      await tester.pump(const Duration(seconds: 2));
      expect(shown(), isEmpty);
      toasts.dispose();
    });

    testWidgets('the action runs once and closes only its own toast', (tester) async {
      var undone = 0;
      await pumpHost(tester);
      toasts.show('Chore done', actionLabel: 'Undo', onAction: () => undone++);
      toasts.show('Synced');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Undo'));
      await tester.pump();
      expect(undone, 1);
      expect(shown(), ['Synced']);
      await tester.pump(const Duration(seconds: 5));
      expect(undone, 1);
      toasts.dispose();
    });


    testWidgets('UX-14: toasts are live regions with a dismiss control and stay longer when actionable', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpHost(tester);
      toasts.show('Saved', emoji: '✅');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final live = tester.getSemantics(find.byWidgetPredicate((w) => w is Semantics && w.properties.liveRegion == true));
      expect(live.flagsCollection.isLiveRegion, isTrue);
      expect(live.label, contains('Saved'));
      expect(tester.getSemantics(find.byWidgetPredicate((w) => w is Semantics && w.properties.identifier == 'toast.dismiss')).flagsCollection.isButton, isTrue);
      await tester.tap(find.byWidgetPredicate((w) => w is Semantics && w.properties.identifier == 'toast.dismiss'));
      await tester.pump();
      expect(shown(), isEmpty);
      toasts.show('Removed', actionLabel: 'Undo', onAction: () {});
      expect(toasts.items.single.duration, const Duration(seconds: 8));
      toasts.dispose();
      handle.dispose();
    });

    testWidgets('one still up when the app closes has no timer left to fire', (tester) async {
      toasts.show('Saved');
      toasts.dispose(); // the test fails on a pending timer
    });
  });

  group('§9.3 PIN pad lockout', () {
    const waiting = 'Too many tries — wait a moment';
    final tries = <String>[];
    setUp(tries.clear);

    Widget pad(DateTime? until) => _host(DPinPad(lockedUntil: until, onSubmit: (pin) async {
          tries.add(pin);
          return pin == '2468';
        }));
    Future<void> type(WidgetTester tester, String pin) async {
      for (final d in pin.split('')) {
        await tester.tap(find.text(d));
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    testWidgets('a wrong PIN says so until the next key', (tester) async {
      await tester.pumpWidget(pad(null));
      await type(tester, '1111');
      expect(find.text('That PIN didn’t match'), findsOneWidget);
      await type(tester, '2');
      expect(find.text('That PIN didn’t match'), findsNothing);
    });

    testWidgets('a custom failure message replaces the wrong-PIN text', (tester) async {
      await tester.pumpWidget(_host(DPinPad(
        onSubmit: (pin) async => false,
        failureMessage: () => 'Couldn’t reach the Hub',
      )));
      await type(tester, '1111');
      expect(find.text('Couldn’t reach the Hub'), findsOneWidget);
      expect(find.text('That PIN didn’t match'), findsNothing);
    });

    testWidgets('locked, it says to wait and no key counts, not even toward the next try', (tester) async {
      await tester.pumpWidget(pad(DateTime.now().add(const Duration(minutes: 1))));
      expect(find.text(waiting), findsOneWidget);
      await type(tester, '2468');
      expect(tries, isEmpty);
      await tester.pumpWidget(pad(DateTime.now().subtract(const Duration(seconds: 1))));
      expect(find.text(waiting), findsNothing);
      await type(tester, '2468');
      expect(tries, ['2468']);
    });

    testWidgets('the wait ends by itself: the message goes and the keys work', (tester) async {
      await tester.pumpWidget(pad(null));
      await type(tester, '1111');
      // The fifth wrong PIN: its owner hands the pad a time to wait for.
      await tester.pumpWidget(pad(DateTime.now().add(const Duration(milliseconds: 300))));
      expect(find.text(waiting), findsOneWidget);
      // The pad compares with the real clock; its timer runs on the test's.
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 350)));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text(waiting), findsNothing);
      expect(find.text('That PIN didn’t match'), findsNothing);
      await type(tester, '2468');
      expect(tries, ['1111', '2468']);
    });

    testWidgets('closed while locked, it leaves no timer', (tester) async {
      await tester.pumpWidget(pad(DateTime.now().add(const Duration(minutes: 1))));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('L1: lockout counts down on the supplied clock, not wall time', (tester) async {
      final tries = <String>[];
      var now = DateTime(2026, 10, 3, 8, 30);
      final until = now.add(const Duration(seconds: 30));
      Widget pad() => _host(DPinPad(
            lockedUntil: until,
            now: () => now,
            onSubmit: (pin) async {
              tries.add(pin);
              return pin == '2468';
            },
          ));
      await tester.pumpWidget(pad());
      expect(find.text(waiting), findsOneWidget);
      expect(find.textContaining(RegExp(r'^\d+s$')), findsOneWidget);
      await type(tester, '2468');
      expect(tries, isEmpty, reason: 'keys are disabled while the app clock is locked');
      now = until.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(waiting), findsNothing, reason: 'the countdown follows the app clock');
      await type(tester, '2468');
      expect(tries, ['2468']);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('stepper', () {
    testWidgets('steps by its step and stops at both ends', (tester) async {
      var value = 10;
      await tester.pumpWidget(_host(StatefulBuilder(
        builder: (context, setState) => DStepper(value: value, min: 5, max: 20, step: 5, format: (v) => '$v min', onChanged: (v) => setState(() => value = v)),
      )));
      Future<void> tap(IconData icon) async {
        await tester.tap(find.byIcon(icon));
        await tester.pumpAndSettle();
      }

      expect(find.text('10 min'), findsOneWidget);
      for (var i = 0; i < 3; i++) {
        await tap(Icons.add_rounded);
      }
      expect(value, 20);
      expect(find.text('20 min'), findsOneWidget);
      for (var i = 0; i < 5; i++) {
        await tap(Icons.remove_rounded);
      }
      expect(value, 5);
    });

    testWidgets('a step that would pass the end is off, not cut short', (tester) async {
      var changes = 0;
      await tester.pumpWidget(_host(DStepper(value: 9, max: 10, step: 5, onChanged: (_) => changes++)));
      await tester.tap(find.byIcon(Icons.add_rounded));
      await tester.pumpAndSettle();
      expect(changes, 0);
    });
  });
}
