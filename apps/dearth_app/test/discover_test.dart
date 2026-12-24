import 'package:dearth_app/features/meals/discover_view.dart';
import 'package:dearth_app/features/meals/meals_data.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Answers each feed with one recipe named after how often it was asked.
class _Source extends CatalogRecipeSource {
  final asked = <RecipeFeed, int>{};
  bool away = false;

  @override
  Future<List<RecipeData>> feed(RecipeFeed feed) async {
    final n = asked.update(feed, (n) => n + 1, ifAbsent: () => 1);
    if (away) throw Exception('the Hub is away');
    return [RecipeData(source: 'test', id: '${feed.id}-$n', title: '${feed.id} $n')];
  }
}

/// Discover on a wall that stays up for weeks (SPEC FR-RCP-04).
void main() {
  late _Source source;
  late ValueNotifier<bool> onScreen;

  setUp(() {
    source = _Source();
    onScreen = ValueNotifier(true);
  });

  Future<void> show(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        recipeSourceProvider.overrideWithValue(source),
        planPairsProvider.overrideWith((ref) async => const []),
        localRecipesProvider.overrideWith((ref) => Stream.value(const {})),
        familyRatingProvider.overrideWithValue(const {}),
      ],
      child: MaterialApp(
        theme: buildThemeData(DTheme(colors: DColors.light, scale: 1, displayClass: DisplayClass.wallL, policy: TierPolicy.of(PerfTier.t2))),
        home: Material(
          // As the shell keeps the screens behind the one shown.
          child: ValueListenableBuilder(
            valueListenable: onScreen,
            builder: (context, on, child) => TickerMode(enabled: on, child: child!),
            child: const DiscoverView(),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
  }

  Future<void> wait(WidgetTester tester, Duration d) async {
    await tester.pump(d);
    await tester.pump();
    await tester.pump();
  }

  testWidgets('FR-RCP-04: a feed on screen is fetched again after some hours', (tester) async {
    await show(tester);
    expect(find.text('popular 1'), findsOneWidget);
    await wait(tester, const Duration(hours: 5));
    expect(find.text('popular 1'), findsOneWidget);
    await wait(tester, const Duration(hours: 2));
    expect(find.text('popular 2'), findsOneWidget);
    expect(find.text('popular 1'), findsNothing);
  });

  testWidgets('FR-RCP-04: a feed behind another screen waits until it shows again', (tester) async {
    await show(tester);
    onScreen.value = false;
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await wait(tester, const Duration(hours: 6));
    }
    expect(source.asked[RecipeFeed.popular], 1, reason: 'nobody is looking');
    onScreen.value = true;
    await wait(tester, Duration.zero);
    expect(find.text('popular 2'), findsOneWidget);
  });

  testWidgets('FR-RCP-04: while the Hub is away the recipes stay, and it asks again', (tester) async {
    await show(tester);
    source.away = true;
    await wait(tester, const Duration(hours: 6));
    // Riverpod's own retries come first, a few seconds apart.
    for (var i = 0; i < 60; i++) {
      await wait(tester, const Duration(seconds: 1));
    }
    expect(source.asked[RecipeFeed.popular], greaterThan(5));
    expect(find.text('popular 1'), findsOneWidget);
    expect(find.text('Recipes aren’t available right now.'), findsNothing);

    source.away = false;
    await wait(tester, const Duration(minutes: 5));
    expect(find.text('popular 1'), findsNothing);
    expect(find.textContaining('popular '), findsOneWidget);
  });
}
