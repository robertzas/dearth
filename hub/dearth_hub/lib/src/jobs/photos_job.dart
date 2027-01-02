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
  cancelPickerPoll(id);
  final db = kernel.db;
  final items = await (db.select(db.photoItems)..where((t) => t.sourceId.equals(id) & t.deleted.equals(false))).get();
  await kernel.write([
    for (final i in items) kernel.mutator.makeOp('photo_items', i.id, const {}, kind: OpKind.delete),
    kernel.mutator.makeOp('photo_sources', id, const {}, kind: OpKind.delete),
  ]);
}

List<String> _pickerSessionsOf(Map<String, Object?> state) => [
      if (state['sessionId'] case final String id) id, // as it was kept until 2026-12
      ...(state['sessions'] as List? ?? const []).whereType<String>(),
    ];

Map<String, String> _pickerAccountsOf(Map<String, Object?> state) => {
      if (state['accounts'] is Map)
        for (final MapEntry(:key, :value) in (state['accounts']! as Map).entries)
          if (value is String && value.isNotEmpty) '$key': value,
    };

/// Adds a Google picker session to photo source [source], or closes [done]. A
/// source can have several: the family may pick again while the first pick is
/// still coming in. [account] is stored with the session so polling it later
/// uses the same Google account even if accounts are reordered or removed.
Future<void> changePickerSessions(JobStore jobs, String source, {String? add, Iterable<String> done = const [], String? account}) => jobs.db.transaction(() async {
      final state = await jobs.data('gpicker:$source');
      final open = _pickerSessionsOf(state);
      final accounts = _pickerAccountsOf(state);
      final closing = done.toSet();
      for (final id in closing) {
        accounts.remove(id);
      }
      if (add != null && account != null && account.isNotEmpty) accounts[add] = account;
      await jobs.write('gpicker:$source', data: {
        'sessions': [for (final id in open) if (!closing.contains(id)) id, ?add],
        if (accounts.isNotEmpty) 'accounts': accounts,
      });
    });

/// The picker sessions of [source] whose photos aren't all in, oldest first.
Future<List<String>> pickerSessions(JobStore jobs, String source) async => _pickerSessionsOf(await jobs.data('gpicker:$source'));

/// Per-source Google Photos picker poll cancellation (HUB-17). A token owns
/// its timer/wait so deletion or Hub shutdown stops it at once.
final Map<String, PickerPoll> _pickerPolls = {};

/// Stops the picker poll for one photo source (when it is deleted).
void cancelPickerPoll(String sourceId) {
  _pickerPolls.remove(sourceId)?.cancel();
}

/// Stops every picker poll (Hub shutdown / tests).
void cancelPickerPolls() => cancelAllPickerPolls();

/// Stops every picker poll; also re-exported by the admin photo routes module
/// so callers that imported it there keep working.
void cancelAllPickerPolls() {
  for (final poll in _pickerPolls.values) {
    poll.cancel();
  }
  _pickerPolls.clear();
}

/// Starts a poll for [sourceId], cancelling any previous one (a newer session
/// replaces it).
PickerPoll startPickerPoll(String sourceId) {
  cancelPickerPoll(sourceId);
  final poll = PickerPoll(sourceId);
  _pickerPolls[sourceId] = poll;
  return poll;
}

/// Called by the poll loop when it ends; removes it only if it is still current.
void finishPickerPoll(PickerPoll poll) {
  if (identical(_pickerPolls[poll.sourceId], poll)) _pickerPolls.remove(poll.sourceId);
  poll.cancel(); // drop any pending timer without affecting a newer poll
}

class PickerPoll {
  PickerPoll(this.sourceId);
  final String sourceId;
  bool _cancelled = false;
  Timer? _timer;
  Completer<bool>? _waiter;

  bool get cancelled => _cancelled;

  /// Waits [delay], returning false when the poll was cancelled meanwhile.
  Future<bool> wait(Duration delay) {
    if (_cancelled) return Future.value(false);
    final waiter = Completer<bool>();
    _waiter = waiter;
    _timer = Timer(delay, () {
      if (!identical(_waiter, waiter)) return;
      _waiter = null;
      _timer = null;
      if (!waiter.isCompleted) waiter.complete(!_cancelled);
    });
    return waiter.future;
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _timer?.cancel();
    _timer = null;
    final waiter = _waiter;
    _waiter = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete(false);
  }
}

/// Photo sources → normalized blobs + `photo_items` (SPEC §13.5). Sources are
/// listed, new items downloaded with bounded concurrency into display-ready
/// 2048-px derivatives, and items that left the source are tombstoned.
class PhotosJob implements HubJob, StoppableJob {
  PhotosJob(this.integrations, this.blobs, this.jobs, this.config, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final Integrations integrations;
  final BlobStore blobs;
  final JobStore jobs;
  final HubConfig config;
  final DateTime Function() _clock;
  bool _stopping = false;

  @override
  void requestStop() => _stopping = true;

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
    final now = _clock();
    _cooldown.removeWhere((_, c) => !now.isBefore(c.until));
    var next = _backlog ? _catchUp : const Duration(minutes: 60);
    for (final c in _cooldown.values) {
      final d = c.until.difference(now) + const Duration(seconds: 1);
      if (d <= Duration.zero) continue;
      if (d < next) next = d < _catchUp ? _catchUp : d;
    }
    return next;
  }

  DearthDb get db => integrations.db;

  @override
  Future<void> run() async {
    if (_stopping) return;
    await _foldDuplicates();
    if (_stopping) return;
    final catchUp = _backlog;
    final sources = await (db.select(db.photoSources)..where((t) => t.enabled.equals(true) & t.deleted.equals(false))).get();
    if (_stopping) return;
    if (!catchUp) _failed.clear();
    _backlog = false;
    final now = _clock();
    _cooldown.removeWhere((_, c) => !now.isBefore(c.until));
    for (final s in sources) {
      if (_stopping) break;
      final cool = _cooldown[s.id];
      if (cool != null && now.isBefore(cool.until)) continue;
      try {
        final cfg = decodeJsonMap(s.config);
        final cached = _listings[s.id];
        final fresh = cached != null && cached.config == s.config && now.difference(cached.at) < _listingFresh;
        final listing = catchUp && fresh ? cached : await _relist(s, cfg);
        if (_stopping) break;
        final (added, left) = await _sync(s, listing.items, prune: listing.prune && !identical(listing, cached));
        if (_stopping) {
          // Shutting down mid-import: leave picker sessions open and the
          // backlog set so the next run catches up instead of reporting ok.
          if (left > 0) _backlog = true;
          return;
        }
        _cooldown.remove(s.id);
        // One that failed is tried again hourly, for as long as Google keeps the pick.
        if (left == 0 && !listing.items.any((i) => _failed.contains('${s.id}/${i.remoteId}'))) await _closePicked(s, listing.sessions);
        final title = listing.title;
        if (left > 0) _backlog = true;
        final count = await (db.select(db.photoItems)..where((t) => t.sourceId.equals(s.id) & t.deleted.equals(false))).get();
        await integrations.kernel.upsertChanged('photo_sources', s.id, {
          'status': left > 0 ? 'adding photos · ${count.length} of ${count.length + left}' : (added == 0 ? 'ok' : 'ok · $added new'),
          'item_count': count.length,
          if (title != null && s.name == 'Photos') 'name': title,
        });
      } on Object catch (e) {
        _cooldown.remove(s.id);
        if (!_isBusy(e)) {
          _log.warning('Photo source ${s.name} failed: $e');
          await integrations.kernel.upsertChanged('photo_sources', s.id, {'status': 'error · ${e is StateError ? e.message : e}'});
          continue;
        }
        // The provider is busy or asked us to wait: back off, keep what's in.
        e as ProviderException;
        final wait = cool == null ? const Duration(minutes: 1) : Duration(minutes: (cool.wait.inMinutes * 2).clamp(1, 60));
        final until = _clock().add(e.retryAfter != null && e.retryAfter! > wait ? e.retryAfter! : wait);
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
    // Not kept for the catch-up runs: the family may have picked more by then,
    // and Google's addresses and sign-in are good for an hour.
    if (s.kind == 'google') {
      final (items, sessions) = await _pickerItems(s);
      return _Listing(s.config, _clock(), null, items, false, sessions: sessions);
    }
    final (title, items, prune) = await _list(s, cfg);
    final listing = _Listing(s.config, _clock(), title, items, prune);
    // A stopped listing is incomplete: never reuse it on the next catch-up
    // run (which could prune photos the walk never reached).
    if (!_stopping) _listings[s.id] = listing;
    return listing;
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
        if (_stopping) break;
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
        final (items, truncated) = await _scanFolder(path);
        // A share that isn't mounted is an empty folder: its photos aren't gone.
        if (items.isEmpty && await _hasPhotos(s.id)) throw StateError('No pictures in $path (not mounted?); its photos are kept');
        if (truncated) _log.warning('Photo folder $path has more than $_maxFolderPhotos pictures; keeping photos not in this listing');
        return (null, items, !truncated);
      case 'amazon':
        final link = AmazonShareLink.parse(cfg['shareUrl'] as String? ?? '');
        if (link == null) throw StateError('Invalid Amazon share link');
        final listing = await AmazonSharedAlbum(fetcher).listWithTruncation(link, shouldStop: () => _stopping);
        if (listing.truncated) _log.warning('Amazon album ${s.name} is larger than the listing limit; keeping photos not in this listing');
        return (listing.title, listing.photos.map(_Item.remote).toList(), !listing.truncated);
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

  Future<(List<_Item>, bool)> _scanFolder(String path) async {
    final (files, truncated) = await _scanAside(path);
    return ([for (final (name, modifiedMs) in files) _Item(remoteId: name, file: File(p.join(path, name)), takenMs: modifiedMs)], truncated);
  }

  GooglePhotosPicker _pickerFor(String account) => GooglePhotosPicker(integrations.fetcher, () => integrations.googleAccessToken(account));

  /// What the family has picked, and the sessions it was picked in. They stay
  /// open until every photo is in: a refusal or a restart halfway through
  /// lists them again. Each session remembers its Google account, so account
  /// reordering/deletion cannot poll the wrong token (HUB-17).
  Future<(List<_Item>, List<String>)> _pickerItems(PhotoSource s) async {
    final state = await jobs.data('gpicker:${s.id}');
    final open = _pickerSessionsOf(state);
    if (open.isEmpty) return (const <_Item>[], const <String>[]);
    final stored = _pickerAccountsOf(state);
    final accounts = await integrations.googleAccounts();
    final fallback = accounts.firstOrNull;
    String? accountFor(String session) {
      final chosen = stored[session] ?? fallback;
      return chosen != null && accounts.contains(chosen) ? chosen : null;
    }

    final pickers = <String, GooglePhotosPicker>{};
    final items = <String, _Item>{};
    final picked = <String>[];
    for (final id in open) {
      if (_stopping) break;
      final account = accountFor(id);
      if (account == null) {
        // The Google account this pick was made with is gone; it can never
        // complete, so drop it rather than blocking every later pick.
        _log.warning('Google Photos pick for ${s.name} lost its account; ask the family to pick again');
        await changePickerSessions(jobs, s.id, done: [id]);
        continue;
      }
      final picker = pickers.putIfAbsent(account, () => _pickerFor(account));
      try {
        if (!(await picker.getSession(id)).itemsSet) continue;
        for (final photo in await picker.listItems(id)) {
          items[photo.remoteId] = _Item.remote(photo);
        }
        picked.add(id);
      } on ProviderException catch (e) {
        if (e.isRetryable || e.status == 401) rethrow;
        // Expired, or another account's: it must not hold up a newer pick.
        _log.warning('Google closed a pick for ${s.name}; photos not in yet have to be picked again: $e');
        await changePickerSessions(jobs, s.id, done: [id]);
      }
    }
    return (items.values.toList(), picked);
  }

  /// Every photo of [sessions] is in.
  Future<void> _closePicked(PhotoSource s, List<String> sessions) async {
    if (sessions.isEmpty || _stopping) return;
    final state = await jobs.data('gpicker:${s.id}');
    final accounts = await integrations.googleAccounts();
    final stored = _pickerAccountsOf(state);
    final fallback = accounts.firstOrNull;
    final pickers = <String, GooglePhotosPicker>{};
    final toDelete = <(String, GooglePhotosPicker)>[];
    for (final id in sessions) {
      final account = stored[id] ?? fallback;
      if (account == null || !accounts.contains(account)) continue;
      final picker = pickers.putIfAbsent(account, () => _pickerFor(account));
      toDelete.add((id, picker));
    }
    await changePickerSessions(jobs, s.id, done: sessions);
    for (final (id, picker) in toDelete) {
      unawaited(picker.deleteSession(id).catchError((Object _) {}));
    }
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
      if (ready.isEmpty) return;
      final ops = [...ready];
      ready.clear();
      await kernel.write(ops);
      added += ops.length;
    }

    final queue = [...fresh];
    ProviderException? busy;
    Future<void> worker() async {
      while (queue.isNotEmpty && busy == null && !_stopping) {
        final item = queue.removeLast();
        final BlobEntry? blob;
        try {
          final file = item.file;
          if (file != null) {
            final stat = await file.stat();
            if (stat.size > BlobStore.maxUploadBytes) {
              _failed.add('${s.id}/${item.remoteId}');
              _log.warning('Skipping ${item.remoteId}: file is ${stat.size} bytes, over the ${BlobStore.maxUploadBytes} byte limit');
              continue;
            }
            blob = await blobs.putImage(await file.readAsBytes());
          } else {
            blob = await blobs.fetchRemoteImage(integrations.fetcher, item.remote!.downloadUrl, headers: item.remote!.headers);
          }
        } on Object catch (e) {
          // Busy, not broken: stop the batch rather than hammer it. Keep the
          // item queued so the remaining count stays accurate.
          if (_isBusy(e)) {
            busy ??= e as ProviderException;
            queue.add(item);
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
    if (_stopping) {
      // Items still in the queue were never fetched, and items past this
      // run's batch remain too: count both so run() does not treat the source
      // as finished (closing the picker or writing an ok status).
      return (added, (missing.length - fresh.length) + queue.length);
    }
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
Future<(List<(String, int)>, bool)> _scanAside(String path) => Isolate.run(() => _scan(path));

/// Most pictures one folder scan lists. Past this the listing is incomplete,
/// so the caller must not prune the photos it did not see.
const _maxFolderPhotos = 10000;

(List<(String, int)>, bool) _scan(String path) {
  final dir = Directory(path);
  if (!dir.existsSync()) throw StateError('Folder not found: $path');
  final out = <(String, int)>[];
  var truncated = false;
  for (final f in dir.listSync(recursive: true, followLinks: false).whereType<File>()) {
    final ext = p.extension(f.path).toLowerCase();
    if (!const {'.jpg', '.jpeg', '.png', '.webp', '.heic', '.heif'}.contains(ext)) continue;
    if (p.split(f.path).any((seg) => seg.startsWith('.'))) continue;
    if (out.length >= _maxFolderPhotos) {
      truncated = true;
      break;
    }
    out.add((p.relative(f.path, from: path), f.statSync().modified.millisecondsSinceEpoch));
  }
  return (out, truncated);
}

class _Listing {
  _Listing(this.config, this.at, this.title, this.items, this.prune, {this.sessions = const []});

  /// The source's config when listed: a changed link lists again.
  final String config;
  final DateTime at;
  final String? title;
  final List<_Item> items;
  final bool prune;

  /// The Google picker sessions [items] came from.
  final List<String> sessions;
}

class _Item {
  _Item({required this.remoteId, this.file, this.remote, this.takenMs});
  factory _Item.remote(RemotePhoto r) => _Item(remoteId: r.remoteId, remote: r, takenMs: r.takenMs);
  final String remoteId;
  final File? file;
  final RemotePhoto? remote;
  final int? takenMs;
}
