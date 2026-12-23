import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import '../blobs.dart';
import '../config.dart';
import '../integrations.dart';
import '../kernel.dart';
import '../storage.dart';
import 'scheduler.dart';

final _log = Logger('photos');

/// Removes photo source [id] and every photo it brought, in one write.
Future<void> removePhotoSource(HubKernel kernel, String id) async {
  final db = kernel.db;
  final items = await (db.select(db.photoItems)..where((t) => t.sourceId.equals(id) & t.deleted.equals(false))).get();
  await kernel.write([
    for (final i in items) kernel.mutator.makeOp('photo_items', i.id, const {}, kind: OpKind.delete),
    kernel.mutator.makeOp('photo_sources', id, const {}, kind: OpKind.delete),
  ]);
}

/// Photo sources → normalized blobs + `photo_items` (SPEC §13.5). Sources are
/// listed, new items downloaded with bounded concurrency into display-ready
/// 2048-px derivatives, and items that left the source are tombstoned.
class PhotosJob implements HubJob {
  PhotosJob(this.integrations, this.blobs, this.jobs, this.config);
  final Integrations integrations;
  final BlobStore blobs;
  final JobStore jobs;
  final HubConfig config;

  /// New photos per source per run: bounds one run's downloads and memory,
  /// and lets every source move along. A bigger album comes in batches
  /// [_catchUp] apart, not an hour apart.
  static const _maxNewPerRun = 150;
  static const _catchUp = Duration(seconds: 20);

  /// New photos per write. A write is one message to every display, and one
  /// that shows photos reads the whole list again for each.
  static const _maxPerWrite = 25;

  /// A source still has photos to fetch.
  bool _backlog = false;

  /// Photos that failed to download (source/remote id). Catch-up runs skip
  /// them, so one bad file can't stall an album; the hourly run retries.
  final Set<String> _failed = {};

  /// Each source's last listing. Catch-up runs reuse it and only download:
  /// listing a large Amazon album every 20 s got the Hub refused (HTTP 503
  /// after ~440 photos). The hourly run lists afresh.
  final Map<String, _Listing> _listings = {};
  static const _listingFresh = Duration(minutes: 55);

  /// Sources a provider asked to slow down (429, 5xx): left alone until the
  /// time given, each refusal doubling the wait (1 min → 1 h).
  final Map<String, ({DateTime until, Duration wait})> _cooldown = {};

  @override
  String get id => 'photos';

  @override
  Duration nextDelay() {
    var next = _backlog ? _catchUp : const Duration(minutes: 60);
    final now = DateTime.now();
    for (final c in _cooldown.values) {
      final d = c.until.difference(now) + const Duration(seconds: 1);
      if (d < next) next = d < _catchUp ? _catchUp : d;
    }
    return next;
  }

  DearthDb get db => integrations.db;

  @override
  Future<void> run() async {
    await _foldDuplicates();
    final catchUp = _backlog;
    if (!catchUp) _failed.clear();
    _backlog = false;
    final sources = await (db.select(db.photoSources)..where((t) => t.enabled.equals(true) & t.deleted.equals(false))).get();
    final now = DateTime.now();
    for (final s in sources) {
      final cool = _cooldown[s.id];
      if (cool != null && now.isBefore(cool.until)) continue;
      try {
        final cfg = decodeJsonMap(s.config);
        final cached = _listings[s.id];
        final fresh = cached != null && cached.config == s.config && now.difference(cached.at) < _listingFresh;
        final listing = catchUp && fresh ? cached : await _relist(s, cfg);
        final (added, left) = await _sync(s, listing.items, prune: listing.prune && !identical(listing, cached));
        _cooldown.remove(s.id);
        final title = listing.title;
        if (left > 0) _backlog = true;
        final count = await (db.select(db.photoItems)..where((t) => t.sourceId.equals(s.id) & t.deleted.equals(false))).get();
        await integrations.kernel.upsertChanged('photo_sources', s.id, {
          'status': left > 0 ? 'adding photos · ${count.length} of ${count.length + left}' : (added == 0 ? 'ok' : 'ok · $added new'),
          'item_count': count.length,
          if (title != null && s.name == 'Photos') 'name': title,
        });
      } on Object catch (e) {
        if (!_isBusy(e)) {
          _log.warning('Photo source ${s.name} failed: $e');
          await integrations.kernel.upsertChanged('photo_sources', s.id, {'status': 'error · ${e is StateError ? e.message : e}'});
          continue;
        }
        // The provider is busy or asked us to wait: back off, keep what's in.
        e as ProviderException;
        final wait = cool == null ? const Duration(minutes: 1) : Duration(minutes: (cool.wait.inMinutes * 2).clamp(1, 60));
        final until = DateTime.now().add(e.retryAfter != null && e.retryAfter! > wait ? e.retryAfter! : wait);
        _cooldown[s.id] = (until: until, wait: wait);
        _log.info('Photo source ${s.name} is busy (${e.status}); trying again in ${wait.inMinutes} min');
        await integrations.kernel.upsertChanged('photo_sources', s.id, {'status': 'paused · the service is busy, trying again in ${wait.inMinutes} min'});
      }
    }
    _cooldown.removeWhere((id, _) => !sources.any((s) => s.id == id));
    _listings.removeWhere((id, _) => !sources.any((s) => s.id == id));
  }

  /// A provider refusing for now (429, 5xx), not a broken source.
  static bool _isBusy(Object e) => e is ProviderException && e.status != null && e.isRetryable;

  Future<_Listing> _relist(PhotoSource s, Map<String, Object?> cfg) async {
    final (title, items, prune) = await _list(s, cfg);
    return _listings[s.id] = _Listing(s.config, DateTime.now(), title, items, prune);
  }

  /// One album pasted twice (before the Hub refused that) is one source: the
  /// copy with the most photos stays, the others go with their photos.
  Future<void> _foldDuplicates() async {
    final sources = await (db.select(db.photoSources)..where((t) => t.deleted.equals(false))).get();
    final byKey = <String, List<PhotoSource>>{};
    for (final s in sources) {
      final key = photoSourceKey(s.kind, decodeJsonMap(s.config));
      if (key != null) (byKey[key] ??= []).add(s);
    }
    for (final same in byKey.values.where((l) => l.length > 1)) {
      same.sort((a, b) => b.itemCount != a.itemCount ? b.itemCount.compareTo(a.itemCount) : a.id.compareTo(b.id));
      for (final extra in same.skip(1)) {
        _log.info('Removing duplicate photo source ${extra.name} (${extra.id})');
        await removePhotoSource(integrations.kernel, extra.id);
      }
    }
  }

  /// (album title, photos, prune missing?)
  Future<(String?, List<_Item>, bool)> _list(PhotoSource s, Map<String, Object?> cfg) async {
    final fetcher = integrations.fetcher;
    switch (s.kind) {
      case 'folder':
        final path = cfg['path'] as String? ?? '';
        if (!_allowedFolder(path)) throw StateError('Folder $path is not under DEARTH_PHOTO_DIRS');
        _listings.remove(s.id); // or a catch-up run would use it, and say "ok" over this scan's error
        final items = await _scanFolder(path);
        // A share that isn't mounted is an empty folder: its photos aren't gone.
        if (items.isEmpty && await _hasPhotos(s.id)) throw StateError('No pictures in $path (not mounted?); its photos are kept');
        return (null, items, true);
      case 'amazon':
        final link = AmazonShareLink.parse(cfg['shareUrl'] as String? ?? '');
        if (link == null) throw StateError('Invalid Amazon share link');
        final (title, photos) = await AmazonSharedAlbum(fetcher).list(link);
        return (title, photos.map(_Item.remote).toList(), true);
      case 'immich':
        final key = await integrations.secretField('${SecretIds.immichPrefix}${s.id}', 'apiKey');
        if (key == null) throw StateError('Immich API key missing');
        final client = ImmichClient(fetcher, cfg['url'] as String? ?? '', key);
        final albums = [for (final a in (cfg['albumIds'] as List? ?? const [])) '$a'];
        final photos = <RemotePhoto>[];
        if (albums.isNotEmpty) {
          for (final a in albums) {
            photos.addAll(await client.album(a));
          }
        } else {
          photos.addAll(await client.random((cfg['poolSize'] as num?)?.toInt() ?? 300, favorites: cfg['favorites'] as bool?));
        }
        if (cfg['memories'] == true) {
          final tz = (await integrations.household())?.timezone;
          photos.addAll(await client.memories(HouseholdTime.named(tz).today()));
        }
        return (null, photos.map(_Item.remote).toList(), albums.isNotEmpty);
      case 'google':
        return (null, await _pickerItems(s), false);
      default:
        return (null, const <_Item>[], false);
    }
  }

  bool _allowedFolder(String path) {
    if (path.isEmpty || config.photoDirs.isEmpty) return false;
    final real = p.canonicalize(path);
    return config.photoDirs.any((d) => p.isWithin(p.canonicalize(d), real) || p.canonicalize(d) == real);
  }

  Future<bool> _hasPhotos(String source) async {
    final one = db.select(db.photoItems)
      ..where((t) => t.sourceId.equals(source) & t.deleted.equals(false))
      ..limit(1);
    return (await one.get()).isNotEmpty;
  }

  Future<List<_Item>> _scanFolder(String path) async => [
        for (final (name, modifiedMs) in await _scanAside(path)) _Item(remoteId: name, file: File(p.join(path, name)), takenMs: modifiedMs),
      ];

  Future<List<_Item>> _pickerItems(PhotoSource s) async {
    final stateId = 'gpicker:${s.id}';
    final state = await jobs.data(stateId);
    final sessionId = state['sessionId'] as String?;
    if (sessionId == null) return const [];
    final account = (await integrations.googleAccounts()).firstOrNull;
    if (account == null) return const [];
    final picker = GooglePhotosPicker(integrations.fetcher, () => integrations.googleAccessToken(account));
    final session = await picker.getSession(sessionId);
    if (!session.itemsSet) return const [];
    final items = await picker.listItems(sessionId);
    await jobs.write(stateId, data: {'sessionId': null, 'lastPicked': items.length});
    unawaited(picker.deleteSession(sessionId).catchError((Object _) {}));
    return items.map(_Item.remote).toList();
  }

  /// Fetches up to [_maxNewPerRun] new photos: (added, still to fetch).
  Future<(int, int)> _sync(PhotoSource s, List<_Item> listing, {required bool prune}) async {
    final existing = await (db.select(db.photoItems)..where((t) => t.sourceId.equals(s.id))).get();
    final byRemote = {for (final e in existing) e.remoteId: e};
    final missing = listing.where((i) => (byRemote[i.remoteId] == null || byRemote[i.remoteId]!.deleted) && !_failed.contains('${s.id}/${i.remoteId}')).toList();
    final fresh = missing.take(_maxNewPerRun).toList();
    final kernel = integrations.kernel;
    var added = 0;
    final ready = <Op>[];
    Future<void> writeReady() async {
      final ops = [...ready];
      ready.clear();
      await kernel.write(ops);
      added += ops.length;
    }

    final queue = [...fresh];
    ProviderException? busy;
    Future<void> worker() async {
      while (queue.isNotEmpty && busy == null) {
        final item = queue.removeLast();
        final BlobEntry? blob;
        try {
          blob = item.file != null
              ? await blobs.putImage(await item.file!.readAsBytes())
              : await blobs.fetchRemoteImage(integrations.fetcher, item.remote!.downloadUrl, headers: item.remote!.headers);
        } on Object catch (e) {
          // Busy, not broken: stop the batch rather than hammer it.
          if (_isBusy(e)) {
            busy ??= e as ProviderException;
            continue;
          }
          _failed.add('${s.id}/${item.remoteId}');
          _log.fine('Skipping ${item.remoteId}: $e');
          continue;
        }
        if (blob == null) {
          _failed.add('${s.id}/${item.remoteId}');
          continue;
        }
        ready.add(kernel.mutator.makeOp('photo_items', stableId('photo', [s.id, item.remoteId]), {
          'source_id': s.id,
          'remote_id': item.remoteId,
          'taken_ms': item.takenMs ?? item.remote?.takenMs,
          'width': blob.width ?? item.remote?.width,
          'height': blob.height ?? item.remote?.height,
          'caption': item.remote?.caption,
          'location': item.remote?.location,
          'blob_ref': blob.sha,
          // A photo that comes back still has the family's mark.
          if (byRemote[item.remoteId] == null) 'favorite': item.remote?.favorite ?? false,
          'added_ms': DateTime.now().millisecondsSinceEpoch,
          'deleted': false,
        }));
        if (ready.length >= _maxPerWrite) await writeReady();
      }
    }

    await Future.wait(List.generate(3, (_) => worker()));
    await writeReady(); // what a refusal cut short is kept too
    if (busy != null) throw busy!;
    if (prune) {
      final present = {for (final i in listing) i.remoteId};
      await kernel.write([
        for (final e in existing)
          if (!e.deleted && !present.contains(e.remoteId)) kernel.mutator.makeOp('photo_items', e.id, const {}, kind: OpKind.delete),
      ]);
    }
    return (added, missing.length - fresh.length);
  }
}

/// The pictures under [path], as (path inside it, modified ms), listed in an
/// isolate: a NAS can take minutes over 10,000 files, and on the Hub's own
/// thread sync and every page would wait for it. It stands outside the job so
/// the isolate is sent the path and nothing else.
Future<List<(String, int)>> _scanAside(String path) => Isolate.run(() => _scan(path));

List<(String, int)> _scan(String path) {
  final dir = Directory(path);
  if (!dir.existsSync()) throw StateError('Folder not found: $path');
  final out = <(String, int)>[];
  for (final f in dir.listSync(recursive: true, followLinks: false).whereType<File>()) {
    final ext = p.extension(f.path).toLowerCase();
    if (!const {'.jpg', '.jpeg', '.png', '.webp', '.heic', '.heif'}.contains(ext)) continue;
    if (p.split(f.path).any((seg) => seg.startsWith('.'))) continue;
    out.add((p.relative(f.path, from: path), f.statSync().modified.millisecondsSinceEpoch));
    if (out.length >= 10000) break;
  }
  return out;
}

class _Listing {
  _Listing(this.config, this.at, this.title, this.items, this.prune);

  /// The source's config when listed: a changed link lists again.
  final String config;
  final DateTime at;
  final String? title;
  final List<_Item> items;
  final bool prune;
}

class _Item {
  _Item({required this.remoteId, this.file, this.remote, this.takenMs});
  factory _Item.remote(RemotePhoto r) => _Item(remoteId: r.remoteId, remote: r, takenMs: r.takenMs);
  final String remoteId;
  final File? file;
  final RemotePhoto? remote;
  final int? takenMs;
}
