import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/features/meals/meals_data.dart';
import 'package:dearth_app/features/photos/photos_data.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// SPEC §12.4: a duplicate or losing-HLC op only bumps `sync_seq`; the row's
/// data is unchanged, so its providers must not emit or rebuild watchers.
void main() {
  testWidgets('SPEC §12.4: sync-only row updates emit no provider notifications', (tester) async {
    final h = await AppHarness.demo(tester);
    await h.write((w) => [
          w.op('recipes', 'r1', {'title': 'Soup', 'saved': true}),
          w.op('recipe_ratings', 'rr1', {'recipe_id': 'r1', 'profile_id': 'p-ava', 'score': 5}),
          w.op('photo_items', 'ph1', {'source_id': 'src-nas', 'blob_ref': 'a' * 64, 'taken_ms': 1000}),
        ]);
    await h.settle();

    final counts = <String, int>{'profiles': 0, 'profileMap': 0, 'family': 0, 'kids': 0, 'recipes': 0, 'ratings': 0, 'photos': 0, 'photoItems': 0};
    final subs = [
      h.container.listen(profilesProvider, (_, _) => counts.update('profiles', (v) => v + 1)),
      h.container.listen(profileMapProvider, (_, _) => counts.update('profileMap', (v) => v + 1)),
      h.container.listen(familyProvider, (_, _) => counts.update('family', (v) => v + 1)),
      h.container.listen(kidsProvider, (_, _) => counts.update('kids', (v) => v + 1)),
      h.container.listen(localRecipesProvider, (_, _) => counts.update('recipes', (v) => v + 1)),
      h.container.listen(recipeRatingsProvider, (_, _) => counts.update('ratings', (v) => v + 1)),
      h.container.listen(allPhotoItemsProvider, (_, _) => counts.update('photos', (v) => v + 1)),
      h.container.listen(photoItemsProvider, (_, _) => counts.update('photoItems', (v) => v + 1)),
    ];
    await h.settle(5);
    counts.updateAll((_, _) => 0);

    final store = SyncStore(h.db);
    Future<void> staleOp(String table, String id, Map<String, Object?> fields) async {
      final before = await tester.runAsync(() => store.readRow(table, id));
      expect(before, isNotNull, reason: table);
      final seq = (before!['sync_seq'] as int) + 1;
      final changed = await tester.runAsync(
        () => store.applyOp(
          Op(id: 'stale-$table', table: table, rowId: id, kind: OpKind.upsert, fields: fields, hlc: const Hlc(1, 0, 'stale').pack()),
          seq: seq,
        ),
      );
      expect(changed, isFalse, reason: '$table stale op');
      await h.settle(3);
      final after = await tester.runAsync(() => store.readRow(table, id));
      expect(after!['sync_seq'], seq, reason: '$table bumped sync_seq');
    }

    await staleOp('profiles', 'p-ava', const {'name': 'Lost Name'});
    await staleOp('recipe_ratings', 'rr1', const {'score': 1});
    await staleOp('photo_items', 'ph1', {'blob_ref': 'b' * 64});
    await h.settle(5);
    expect(counts.values, everyElement(0), reason: 'sync-only updates notified: $counts');

    for (final s in subs) {
      s.close();
    }
    await h.shutdown();
  });
}
