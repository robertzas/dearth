import 'dart:async';
import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart';
import 'package:logging/logging.dart';

import 'integrations.dart';

final _log = Logger('recipes');

/// Multi-provider recipe search with caching, discovery feeds and plan-aware
/// recommendations (SPEC §10.5, §13.6). Provider failures degrade to the
/// remaining providers, the recipes remembered from earlier and the bundled
/// catalog.
///
/// Every recipe an API returns is kept in `recipe_cache` indefinitely
/// (owner request, 2026-10-06): when sources fall short (offline, a quota
/// spent, an API gone), remembered recipes that fit fill a search, and
/// "pairs with your plan" ranks everything ever seen.
class RecipeService {
  RecipeService(
    this.integrations,
    this.fetcher, {
    this.discoverDeadline = const Duration(seconds: 8),
    this.discoverProviderTimeout = const Duration(seconds: 6),
  });

  final Integrations integrations;
  final Fetcher fetcher;

  /// One overall deadline for a discovery feed (seasonal asks for three
  /// ingredients): the app waits 15 s for the answer, so slow/unreachable
  /// sources cannot chain past this; the bundled catalog still fills what is
  /// left after it (HUB-8/HUB-9).
  final Duration discoverDeadline;
  final Duration discoverProviderTimeout;

  /// Sources whose calls are metered/rate-limited: never hedge them against a
  /// successful free source (FR-RCP-13/HUB-8). Racion has an hourly cap,
  /// RecipeAPI/Tasty monthly caps, Spoonacular daily points.
  static bool _metered(RecipeProvider p) => p is Spoonacular || p is RecipeApiIo || p is TastyApi || p is Racion;

  /// Answers to recent feeds, so paging and going back don't spend quota.
  /// Search results carry their source metadata too, and in-flight identical
  /// searches share one provider round-trip (HUB-8). The recipes in them are
  /// kept for good in [_remembered].
  final Map<String, (int, List<RecipeData>)> _cache = {};
  final Map<String, ({int expiresAt, AggregatedSearch result})> _searchCache = {};
  final Map<String, Future<AggregatedSearch>> _searchInflight = {};
  static const _ttl = Duration(hours: 12);
  static const _failureTtl = Duration(minutes: 2);
  static const _maxCache = 400;
  static const _minAttempt = Duration(milliseconds: 10);

  /// Every recipe ever fetched, by id: `recipe_cache`, read once.
  Map<String, RecipeData>? _kept;

  /// A recipe returned earlier, from any source, however long ago.
  Future<RecipeData?> known(String id) async => (await _remembered())[id];

  Future<Map<String, RecipeData>> _remembered() async {
    if (_kept != null) return _kept!;
    final db = integrations.db;
    final kept = <String, RecipeData>{};
    for (final row in await db.select(db.recipeCache).get()) {
      try {
        kept[row.id] = RecipeData.fromJson(decodeJsonMap(row.data));
      } on Object catch (e) {
        _log.warning('Skipping remembered recipe ${row.id}: $e');
      }
    }
    return _kept ??= kept;
  }

  /// Sources never kept: the bundled catalog and the family's box are here
  /// already. (Spoonacular's terms forbid storing its recipes; the owner
  /// keeps them anyway for this personal, non-commercial app, 2026-10-06.)
  static const _neverKept = {'catalog', 'box'};

  /// Keeps [recipes] for good: a new one is added, a known one refreshed.
  /// One batch, however many.
  Future<void> _remember(Iterable<RecipeData> recipes) async {
    final fresh = {for (final r in recipes) if (r.id.isNotEmpty && !_neverKept.contains(r.source)) r.id: r};
    if (fresh.isEmpty) return;
    final kept = await _remembered();
    final db = integrations.db;
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.batch((b) {
      for (final r in fresh.values) {
        final data = jsonEncode(r.toJson());
        b.insert(
          db.recipeCache,
          RecipeCacheCompanion.insert(id: r.id, source: r.source, title: r.title, data: data, firstSeenMs: now, lastSeenMs: now),
          onConflict: DoUpdate((_) => RecipeCacheCompanion(source: Value(r.source), title: Value(r.title), data: Value(data), lastSeenMs: Value(now))),
        );
      }
    });
    kept.addAll(fresh);
  }

  /// How many recipes are kept.
  Future<int> rememberedCount() async => (await _remembered()).length;

  /// Every enabled source at once, blended into one list: one shape, the
  /// same dish merged, best fit first, sources taking turns (FR-RCP-13).
  /// Source metadata travels with the result, never in mutable service
  /// state, so concurrent searches cannot mix headers (ARCH-5/HUB-8).
  Future<AggregatedSearch> search(RecipeQuery q) {
    final key = 'search|${q.cacheKey}';
    final now = DateTime.now().millisecondsSinceEpoch;
    final hit = _searchCache[key];
    if (hit != null && now < hit.expiresAt) return Future.value(hit.result);
    final pending = _searchInflight[key];
    if (pending != null) return pending;
    final future = _search(q).then((result) {
      final degraded = result.skipped.isNotEmpty &&
          (result.answered.isEmpty || result.answered.every((id) => id == 'catalog' || id == 'box'));
      final ttl = degraded ? _failureTtl : _ttl;
      _searchCache[key] = (expiresAt: DateTime.now().millisecondsSinceEpoch + ttl.inMilliseconds, result: result);
      if (_searchCache.length > _maxCache) _searchCache.remove(_searchCache.keys.first);
      return result;
    }).whenComplete(() {
      _searchInflight.remove(key);
    });
    _searchInflight[key] = future;
    return future;
  }

  Future<AggregatedSearch> _search(RecipeQuery q) async {
    final found = await searchEverywhere(await integrations.recipeProviders(), q, onError: (p, e) {
      if (e is! QuotaExceededException) _log.warning('Recipe provider $p left out: $e');
    });
    await _remember(found.recipes);
    // Short of a full page (a source offline or out of quota): the recipes
    // remembered from earlier that fit come after.
    if (found.recipes.length < q.limit) {
      final have = {for (final r in found.recipes) _titleKey(r.title)};
      final extra = [
        for (final r in matchRecipes((await _remembered()).values, RecipeQuery(text: q.text, cuisine: q.cuisine, category: q.category, maxMinutes: q.maxMinutes, includeIngredients: q.includeIngredients, excludeIngredients: q.excludeIngredients, limit: q.limit * 2)))
          if ((q.diet == null || r.diets.contains(q.diet)) && have.add(_titleKey(r.title))) r,
      ];
      return AggregatedSearch([...found.recipes, ...extra].take(q.limit).toList(), answered: found.answered, skipped: found.skipped);
    }
    return found;
  }

  static String _titleKey(String title) => title.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');

  /// Forgets cached answers (a source was switched on or off, or got a key).
  void clearCache() {
    _cache.clear();
    _searchCache.clear();
  }

  /// Discovery feeds (FR-RCP-04).
  Future<List<RecipeData>> discover(String feed, {int limit = 12, String? arg, int? month}) {
    return _cached('feed|$feed|$arg|$limit|$month', () async {
      final deadline = _Deadline(discoverDeadline);
      final providers = await integrations.recipeProviders();
      final catalog = providers.whereType<CatalogRecipes>().firstOrNull ?? CatalogRecipes();
      final online = providers.where((p) => p is! CatalogRecipes).toList();
      // Free/unlimited sources first, metered/limited ones last: a successful
      // free source must never spend another provider's quota (HUB-8).
      final ordered = [...online.where((p) => !_metered(p)), ...online.where(_metered)];
      var onlineHit = false;
      var onlineTrouble = false;

      Future<List<RecipeData>> first(Future<List<RecipeData>> Function(RecipeProvider p) run) async {
        for (final p in ordered) {
          final remaining = deadline.remaining;
          if (remaining < _minAttempt) {
            onlineTrouble = true; // the feed deadline cut an online source short
            break;
          }
          final budget = remaining < discoverProviderTimeout ? remaining : discoverProviderTimeout;
          final r = await _attempt(p.id, () => run(p).timeout(budget), onFailure: () => onlineTrouble = true);
          if (r.isNotEmpty) {
            onlineHit = true;
            return r;
          }
        }
        return const [];
      }

      Future<List<RecipeData>> bounded(RecipeProvider p, Future<List<RecipeData>> Function() run) async {
        final remaining = deadline.remaining;
        if (remaining < _minAttempt) {
          onlineTrouble = true;
          return const [];
        }
        final budget = remaining < discoverProviderTimeout ? remaining : discoverProviderTimeout;
        final r = await _attempt(p.id, () => run().timeout(budget), onFailure: () => onlineTrouble = true);
        if (r.isNotEmpty) onlineHit = true;
        return r;
      }

      Future<List<RecipeData>> build() async {
        switch (feed) {
          case 'popular':
            final spoon = online.whereType<Spoonacular>().firstOrNull;
            final r = spoon == null ? <RecipeData>[] : await bounded(spoon, () => spoon.search(RecipeQuery(sortByPopularity: true, limit: limit)));
            return _dedupe([...r, ...await first((p) => p.random(limit)), ...await catalog.random(limit)]).take(limit).toList();
          case 'surprise':
            return _dedupe([...await first((p) => p.random(6)), ...await catalog.random(limit)]).take(limit).toList();
          case 'quick':
            return _dedupe([
              ...await first((p) => p.search(RecipeQuery(maxMinutes: 30, limit: limit, category: p is TheMealDb ? null : 'main course'))),
              ...await catalog.search(RecipeQuery(maxMinutes: 30, limit: limit)),
            ]).where((r) => (r.minutes ?? 30) <= 30).take(limit).toList();
          case 'seasonal':
            final produce = kSeasonalProduce[month ?? DateTime.now().month] ?? const [];
            final hits = <RecipeData>[];
            for (final item in produce.take(3)) {
              hits.addAll(await first((p) => p.search(RecipeQuery(includeIngredients: [item], limit: 4))));
              hits.addAll(await catalog.search(RecipeQuery(includeIngredients: [item], limit: 3)));
            }
            return _dedupe(hits).take(limit).toList();
          case 'cuisine':
            return _dedupe([
              ...await first((p) => p.search(RecipeQuery(cuisine: arg, limit: limit))),
              ...await catalog.search(RecipeQuery(cuisine: arg, limit: limit)),
            ]).take(limit).toList();
          case 'toddler':
            final kid = await catalog.search(RecipeQuery(limit: limit));
            return kid.where((r) => !r.ingredients.any((i) => i.key.contains('chili') || i.key.contains('cayenne'))).take(limit).toList();
          default:
            return catalog.random(limit);
        }
      }

      final items = await build();
      // A catalog-only answer because online sources failed or ran out of time
      // is not cached for half a day; the next feed request retries them (M8).
      return (items: items, degraded: online.isNotEmpty && onlineTrouble && !onlineHit);
    });
  }

  Future<List<String>> cuisines() async {
    final providers = await integrations.recipeProviders();
    for (final p in providers) {
      final c = await _safe(p.id, p.cuisines);
      if (c.isNotEmpty) return c;
    }
    return const [];
  }

  Future<RecipeData> importUrl(String url) async {
    final r = await RecipeImporter(fetcher).importUrl(Uri.parse(url));
    await _remember([r]);
    return r;
  }

  /// "Pairs with your plan" (FR-RCP-09): candidates come from the catalog,
  /// everything seen recently, provider ingredient searches for the plan's
  /// most perishable ingredients, and the family recipe box (FR-RCP-11).
  Future<List<ReuseScore>> recommend(List<RecipeData> planned, {Set<String> excluded = const {}, Map<String, double> ratings = const {}, int limit = 12}) async {
    final plan = PlanContext.fromRecipes(planned);
    final candidates = <String, RecipeData>{for (final r in recipeCatalog) r.id: r, ...await _remembered()};
    if (!plan.isEmpty) {
      // Unmetered sources only: three ingredient searches would spend a
      // tenth of Racion's hour, or a day of RecipeAPI.io, Tasty and
      // Spoonacular (HUB-8/M5).
      final providers = (await integrations.recipeProviders()).where((p) => p is! CatalogRecipes && !_metered(p));
      final keys = plan.perishablesFirst.take(3).toList();
      // Parallel with a per-call deadline instead of a long sequential chain
      // (HUB-8); each provider still gets its own error isolation.
      final answers = await Future.wait([
        for (final key in keys)
          for (final p in providers) _safe(p.id, () => p.search(RecipeQuery(includeIngredients: [key], limit: 6)).timeout(const Duration(seconds: 6))),
      ]);
      final foundAll = [for (final found in answers) ...found];
      await _remember(foundAll);
      for (final r in foundAll) {
        candidates[r.id] = r;
      }
    }
    // The family box: their own recipes, and their versions of others'
    // (an edited copy replaces the source's).
    final db = integrations.db;
    for (final row in await (db.select(db.recipes)..where((r) => r.saved.equals(true) & r.deleted.equals(false))).get()) {
      final r = RecipeData.fromRow(row);
      if (r.sourceId != null) candidates.removeWhere((_, c) => c.source == r.source && c.sourceId == r.sourceId);
      candidates[r.id] = r;
    }
    final plannedTitles = {for (final r in planned) r.title.toLowerCase()};
    final ranked = rankForPlan(
      candidates.values.where((r) => !plannedTitles.contains(r.title.toLowerCase())),
      plan,
      excluded: excluded,
      ratings: ratings,
    );
    return ranked.take(limit).toList();
  }

  Future<List<RecipeData>> _cached(String key, Future<({List<RecipeData> items, bool degraded})> Function() load) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final hit = _cache[key];
    if (hit != null && now < hit.$1) return hit.$2;
    final loaded = await load();
    await _remember(loaded.items);
    // A degraded (catalog-only after online failures) answer is retried on
    // the next request instead of hiding the recovery for 12 hours (M8).
    if (loaded.degraded) return loaded.items;
    if (_cache.length >= _maxCache) _cache.remove(_cache.keys.first);
    _cache[key] = (now + _ttl.inMilliseconds, loaded.items);
    return loaded.items;
  }

  Future<List<T>> _attempt<T>(String provider, Future<List<T>> Function() run, {required void Function() onFailure}) async {
    try {
      return await run();
    } on QuotaExceededException {
      onFailure();
      return const [];
    } on Object catch (e) {
      onFailure();
      _log.warning('Recipe provider $provider failed: $e');
      return const [];
    }
  }

  Future<List<T>> _safe<T>(String provider, Future<List<T>> Function() run) => _attempt(provider, run, onFailure: () {});

  static List<RecipeData> _dedupe(Iterable<RecipeData> items) {
    final seen = <String>{};
    return [
      for (final r in items)
        if (seen.add(r.title.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), ''))) r,
    ];
  }
}

class _Deadline {
  _Deadline(this._limit) : _watch = Stopwatch()..start();
  final Duration _limit;
  final Stopwatch _watch;
  Duration get remaining {
    final left = _limit - _watch.elapsed;
    return left.isNegative ? Duration.zero : left;
  }
}
