import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/data/same_rows.dart';
import '../../core/providers.dart';

final photoSourcesProvider = StreamProvider<List<PhotoSource>>((ref) {
  final db = ref.watch(dbProvider);
  return (db.select(db.photoSources)..where((s) => s.deleted.equals(false)))
      .watch()
      .distinct((a, b) => sameSyncedRows(a, b, (r) => r.toJson()));
});

/// Every photo item of every source, newest first.
final allPhotoItemsProvider = StreamProvider<List<PhotoItem>>((ref) {
  final db = ref.watch(dbProvider);
  return (db.select(db.photoItems)
        ..where((p) => p.deleted.equals(false) & p.blobRef.isNotNull())
        ..orderBy([(p) => OrderingTerm.desc(p.takenMs), (p) => OrderingTerm.desc(p.addedMs)]))
      .watch()
      .distinct((a, b) => sameSyncedRows(a, b, (r) => r.toJson()));
});

/// Every photo, newest first (curation grid). A photo in two sources (one
/// album shared twice, or in two albums of a group) is the same image, so
/// the same blob: it shows once.
final photoItemsProvider = Provider<AsyncValue<List<PhotoItem>>>((ref) => ref.watch(allPhotoItemsProvider).whenData(uniquePhotos));

/// Every photo once, newest first, read straight from the database: for
/// event handlers, where a provider nothing watches has no value yet.
Future<List<PhotoItem>> photoItemsOnce(DearthDb db) async => uniquePhotos(await (db.select(db.photoItems)
      ..where((p) => p.deleted.equals(false) & p.blobRef.isNotNull())
      ..orderBy([(p) => OrderingTerm.desc(p.takenMs), (p) => OrderingTerm.desc(p.addedMs)]))
    .get());

/// [items] without repeats of one image, the first of each kept.
List<PhotoItem> uniquePhotos(List<PhotoItem> items) {
  final seen = <String>{};
  return [for (final p in items) if (seen.add(p.blobRef ?? p.id)) p];
}

/// Photos eligible for the screensaver: enabled sources, not hidden. Null
/// until both queries have loaded, so the frame can tell "still loading"
/// from "no photos" (which falls back to the art pack).
final screensaverPoolProvider = Provider<List<PhotoItem>?>((ref) {
  final sources = ref.watch(photoSourcesProvider).value;
  final items = ref.watch(allPhotoItemsProvider).value;
  if (sources == null || items == null) return null;
  final enabled = {for (final s in sources) if (s.enabled) s.id};
  // Hiding a photo hides the image, whichever copy the grid showed.
  final hidden = {for (final p in items) if (p.hidden) p.blobRef};
  return uniquePhotos([for (final p in items) if (!hidden.contains(p.blobRef) && enabled.contains(p.sourceId)) p]);
});

bool isPortrait(PhotoItem p) => (p.height ?? 0) > (p.width ?? 1) * 1.05;

/// One screen of the frame: a photo, a pair of portraits, or bundled art.
class Slide {
  const Slide.photos(this.photos) : art = null;
  const Slide.art(int this.art) : photos = const [];
  final List<PhotoItem> photos;
  final int? art;

  String get key => art != null ? 'art$art' : photos.map((p) => p.id).join('+');
}

/// Shuffle without repeats until the pool is exhausted, with recent-history
/// suppression across reshuffles (FR-SSV-02), pairing portraits taken near
/// each other on landscape screens (FR-SSV-04). It deals ahead, so the frame
/// can keep the photos coming up on its disk (FR-SSV-06).
class SlideDeck {
  SlideDeck({math.Random? random}) : _random = random ?? math.Random();
  final math.Random _random;

  /// The photos left in this shuffle, by id, and every photo it was made of.
  final List<String> _queue = [];
  final Set<String> _known = {};
  final List<Slide> _ahead = [];
  final List<String> _recent = [];
  List<PhotoItem>? _dealtFrom;
  Map<String, PhotoItem> _pool = const {};
  bool _landscape = true;
  int _artIndex = 0;

  Slide next(List<PhotoItem> pool, {required bool landscape, required int artCount}) {
    if (pool.isEmpty) return Slide.art(_artIndex++ % artCount);
    ahead(pool, landscape: landscape, photos: 1);
    return _ahead.removeAt(0);
  }

  /// The slides [next] gives from here on: enough for [photos] photos, or for
  /// the whole pool when it has fewer.
  List<Slide> ahead(List<PhotoItem> pool, {required bool landscape, required int photos}) {
    _follow(pool, landscape);
    var short = math.min(photos, pool.length) - _ahead.fold(0, (n, s) => n + s.photos.length);
    while (short > 0) {
      final s = _deal();
      _ahead.add(s);
      short -= s.photos.length;
    }
    return List.of(_ahead);
  }

  /// Gives [slide] back, to come next: it couldn't be shown.
  void putBack(Slide slide) => _ahead.insert(0, slide);

  /// Takes up a changed pool: photos that left it (hidden, their album turned
  /// off) aren't dealt, and new ones join this shuffle wherever they fall.
  void _follow(List<PhotoItem> pool, bool landscape) {
    final turned = landscape != _landscape;
    if (identical(pool, _dealtFrom) && !turned) return;
    _dealtFrom = pool;
    _landscape = landscape;
    _pool = {for (final p in pool) p.id: p};
    final again = <String>[];
    final kept = <Slide>[];
    for (final s in _ahead) {
      final here = [for (final p in s.photos) ?_pool[p.id]];
      // Pairs depend on which way the screen is.
      if (turned || here.length < s.photos.length) {
        again.addAll(here.map((p) => p.id));
      } else {
        kept.add(Slide.photos(here));
      }
    }
    _ahead
      ..clear()
      ..addAll(kept);
    _queue
      ..removeWhere((id) => !_pool.containsKey(id))
      ..insertAll(0, again);
    _known.retainWhere(_pool.containsKey);
    final first = _known.isEmpty;
    for (final id in _pool.keys) {
      if (_known.add(id) && !first) _queue.insert(_random.nextInt(_queue.length + 1), id);
    }
  }

  Slide _deal() {
    if (_queue.isEmpty) {
      final recent = _recent.toSet();
      final ids = _pool.keys.toList()..shuffle(_random);
      _queue
        ..addAll(ids.where((id) => !recent.contains(id)))
        ..addAll(ids.where(recent.contains));
    }
    final first = _take(0);
    if (_landscape && isPortrait(first)) {
      final i = _queue.indexWhere((id) => isPortrait(_pool[id]!) && _near(_pool[id]!, first));
      if (i >= 0) return Slide.photos([first, _take(i)]);
    }
    return Slide.photos([first]);
  }

  PhotoItem _take(int index) {
    final id = _queue.removeAt(index);
    _recent.add(id);
    final keep = math.max(1, _pool.length ~/ 2);
    if (_recent.length > keep) _recent.removeRange(0, _recent.length - keep);
    return _pool[id]!;
  }

  bool _near(PhotoItem a, PhotoItem b) {
    if (a.takenMs == null || b.takenMs == null) return a.sourceId == b.sourceId;
    return (a.takenMs! - b.takenMs!).abs() < 3 * 86400000;
  }
}

/// The frame's shuffle, kept while the app runs: each start of the frame goes
/// on where the last one stopped, with the photos already on the disk. `kept`
/// deals only from those, for while the Hub is away.
final slideDecksProvider = Provider<({SlideDeck all, SlideDeck kept})>((ref) => (all: SlideDeck(), kept: SlideDeck()));
