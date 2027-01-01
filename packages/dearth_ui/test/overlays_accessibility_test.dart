import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _host(Widget child) => MaterialApp(
      theme: buildThemeData(DTheme(colors: DColors.light, scale: 1, displayClass: DisplayClass.phone, policy: TierPolicy.of(PerfTier.t2))),
      home: Scaffold(body: Center(child: child)),
    );

Finder _bySemanticsId(String id) => find.byWidgetPredicate((w) => w is Semantics && w.properties.identifier == id);

void main() {
  group('DPinPad variable-length PINs (SPEC §9.1, §9.3)', () {
    testWidgets('4–6 digit pad renders six slots and submits at 4 (OK), 5 (OK) and 6 (automatic)', (tester) async {
      final handle = tester.ensureSemantics();
      final tries = <String>[];
      await tester.pumpWidget(_host(DPinPad(
        minLength: 4,
        maxLength: 6,
        onSubmit: (pin) async {
          tries.add(pin);
          return true;
        },
      )));
      expect(find.descendant(of: _bySemanticsId('pin.dots'), matching: find.byType(DAnimatedBox)), findsNWidgets(6));
      expect(tester.getSemantics(_bySemanticsId('pin.dots')).label, contains('of 6'));

      Future<void> tapKeys(String keys) async {
        for (final k in keys.split('')) {
          await tester.tap(_bySemanticsId('pin.key.$k'));
          await tester.pump();
        }
      }

      await tapKeys('1234');
      expect(tries, isEmpty, reason: 'a 4-digit PIN is complete but may still grow to 5 or 6');
      await tester.tap(_bySemanticsId('pin.key.ok'));
      await tester.pumpAndSettle();
      expect(tries, ['1234']);

      await tapKeys('12345');
      await tester.tap(_bySemanticsId('pin.key.ok'));
      await tester.pumpAndSettle();
      expect(tries, ['1234', '12345']);

      await tapKeys('123456');
      await tester.pumpAndSettle();
      expect(tries, ['1234', '12345', '123456'], reason: 'six digits fills the pad and submits');

      // The accessible cue tracks the entered count.
      await tapKeys('12');
      expect(tester.getSemantics(_bySemanticsId('pin.dots')).label, contains('2 of 6'));
      await hTeardown(tester);
      handle.dispose();
    });

    testWidgets('fixed 5-digit pad renders five slots and submits on the fifth digit', (tester) async {
      final handle = tester.ensureSemantics();
      final tries = <String>[];
      await tester.pumpWidget(_host(DPinPad(
        length: 5,
        onSubmit: (pin) async {
          tries.add(pin);
          return true;
        },
      )));
      expect(find.descendant(of: _bySemanticsId('pin.dots'), matching: find.byType(DAnimatedBox)), findsNWidgets(5));
      expect(tester.getSemantics(_bySemanticsId('pin.dots')).label, contains('of 5'));
      for (final d in '54321'.split('')) {
        await tester.tap(_bySemanticsId('pin.key.$d'));
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(tries, ['54321']);
      await hTeardown(tester);
      handle.dispose();
    });

    testWidgets('a custom failure message is exposed as the identified live-region error', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_host(DPinPad(
        onSubmit: (_) async => false,
        failureMessage: () => 'Couldn’t reach the Hub',
      )));
      expect(_bySemanticsId('pin.live'), findsOneWidget);
      expect(_bySemanticsId('pin.error'), findsNothing);
      for (final d in '1111'.split('')) {
        await tester.tap(_bySemanticsId('pin.key.$d'));
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(_bySemanticsId('pin.error'), findsOneWidget);
      expect(tester.getSemantics(_bySemanticsId('pin.error')).label, 'Couldn’t reach the Hub');
      await tester.tap(_bySemanticsId('pin.key.1'));
      await tester.pump();
      expect(_bySemanticsId('pin.live'), findsOneWidget);
      expect(_bySemanticsId('pin.error'), findsNothing);
      await hTeardown(tester);
      handle.dispose();
    });

    testWidgets('lockout live region announces start and end, never the every-second countdown', (tester) async {
      final handle = tester.ensureSemantics();
      // Long enough that a slow widget startup cannot finish the lockout
      // before the fake-time tick assertion below.
      final until = DateTime.now().add(const Duration(seconds: 4));
      await tester.pumpWidget(_host(DPinPad(
        lockedUntil: until,
        onSubmit: (_) async => true,
      )));
      // Find the live-region node carrying the lockout text.
      final live = find.byWidgetPredicate((w) => w is Semantics && w.properties.liveRegion == true && (w.properties.label?.contains('Too many') ?? false));
      expect(tester.getSemantics(live).label, 'Too many tries. Wait a moment');
      expect(tester.getSemantics(live).label, isNot(contains('second')));
      // A tick redraws the visual countdown but leaves the live label alone.
      await tester.pump(const Duration(seconds: 1));
      expect(tester.getSemantics(live).label, 'Too many tries. Wait a moment');
      expect(find.textContaining(RegExp(r'^\d+s$')), findsOneWidget);

      // Once the wait ends the live region says so once, with no error text.
      await tester.runAsync(() async {
        while (DateTime.now().isBefore(until)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pump(const Duration(seconds: 5));
      final ended = tester.getSemantics(find.byWidgetPredicate((w) => w is Semantics && w.properties.liveRegion == true && w.properties.label == 'You can try your PIN again'));
      expect(ended.label, 'You can try your PIN again');
      final key = tester.getSemantics(_bySemanticsId('pin.key.1'));
      expect(key.flagsCollection.isButton, isTrue);
      await hTeardown(tester);
      handle.dispose();
    });
  });

  group('overlay touch targets and ink (UX-12, UX-13, §11.9)', () {
    testWidgets('toast dismiss control meets the 48 dp touch target on phones', (tester) async {
      final handle = tester.ensureSemantics();
      final toasts = DToastController();
      addTearDown(toasts.dispose);
      await tester.pumpWidget(_host(DToastHost(controller: toasts, child: const SizedBox.expand())));
      toasts.show('Saved');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final dismiss = _bySemanticsId('toast.dismiss');
      expect(dismiss, findsOneWidget);
      final size = tester.getSize(dismiss);
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
      await tester.tap(dismiss);
      await tester.pump();
      expect(toasts.items, isEmpty);
      handle.dispose();
    });

    testWidgets('danger buttons and icon buttons use the palette’s on-danger ink', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: buildThemeData(DTheme(colors: DColors.evening, scale: 1, displayClass: DisplayClass.wallL, policy: TierPolicy.of(PerfTier.t2))),
        home: Scaffold(
          body: Row(
            children: [
              DButton(label: 'Erase', tone: DButtonTone.danger, onPressed: () {}),
              DIconButton(icon: Icons.delete_rounded, label: 'Delete', tone: DButtonTone.danger, onPressed: () {}),
            ],
          ),
        ),
      ));
      final text = tester.widget<Text>(find.text('Erase'));
      expect(text.style?.color, DColors.evening.onDanger);
      final icon = tester.widget<Icon>(find.byIcon(Icons.delete_rounded));
      expect(icon.color, DColors.evening.onDanger);
    });
  });
}

/// Pumps an empty tree so pending timers/controllers are disposed before the
/// next test (the pad's lock timers are canceled in dispose).
Future<void> hTeardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}
