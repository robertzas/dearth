import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final _log = Logger('pictures');

/// What a kept picture counts toward, each with its own ceiling (SPEC §12.1,
/// device disk caches).
enum PictureShelf {
  photos(1536),
  recipes(200),
  faces(300);

  const PictureShelf(this.capMb);
  final int capMb;
}

/// The Hub's pictures kept on this device (SPEC §8.4.7), so a display fetches
/// each one once and still has its photos when the Hub is away (FR-SSV-06).
/// The longest unused go first when a shelf is full.
///
/// They live in the system's cache folder: Android may empty it when storage
/// runs out, and leaves it out of backups. Nothing here ever throws; a folder
/// that can't be used only means nothing is kept.
class PictureStore {
  PictureStore(this._folder, {Map<PictureShelf, int> capBytes = const {}})
      : _shelves = {for (final s in PictureShelf.values) s: _Shelf(capBytes[s] ?? s.capMb << 20)};

  final Future<String> Function() _folder;
  final Map<PictureShelf, _Shelf> _shelves;
  Future<void>? _opening;
  String? _dir;

  /// Goes up when the store is emptied: a picture being saved meanwhile
  /// belongs to the household that left.
  int _emptied = 0;

  /// Reads what is on disk, once. [has], [largest] and [ids] know nothing
  /// before it.
  Future<void> open() => _opening ??= _open();

  Future<void> _open() async {
    try {
      final dir = await _folder();
      for (final MapEntry(key: shelf, value: s) in _shelves.entries) {
        await Directory(p.join(dir, shelf.name)).create(recursive: true);
        for (final (name, bytes, usedMs) in await compute(_scan, p.join(dir, shelf.name))) {
          s.put(name, bytes, usedMs);
        }
      }
      _dir = dir;
    } on Object catch (e) {
      _log.warning('no pictures are kept on this device: $e');
    }
  }

  /// Every whole file of [folder], the longest unused first. What a power cut
  /// left half-written goes.
  static List<(String, int, int)> _scan(String folder) {
    final found = <(String, int, int)>[];
    for (final f in Directory(folder).listSync().whereType<File>()) {
      final stat = f.statSync();
      if (f.path.endsWith(_part) || stat.size == 0) {
        f.deleteSync();
      } else {
        found.add((p.basename(f.path), stat.size, stat.modified.millisecondsSinceEpoch));
      }
    }
    return found..sort((a, b) => a.$3.compareTo(b.$3));
  }

  static const _part = '.part';

  File _file(PictureShelf shelf, String name) => File(p.join(_dir!, shelf.name, name));

  bool has(PictureShelf shelf, String name) => _dir != null && _shelves[shelf]!.files.containsKey(name);

  /// The path of [name], now the last to go. Null when it isn't kept.
  String? use(PictureShelf shelf, String name) {
    if (!has(shelf, name)) return null;
    final s = _shelves[shelf]!;
    final (bytes, usedMs) = s.files[name]!;
    final file = _file(shelf, name);
    // A file's date only orders the files at the next start, so it needn't be
    // written on every view (and a clock that isn't set yet changes nothing).
    final now = DateTime.now();
    final stamp = now.millisecondsSinceEpoch - usedMs > const Duration(hours: 1).inMilliseconds;
    s.put(name, bytes, stamp ? now.millisecondsSinceEpoch : usedMs);
    if (stamp) unawaited(file.setLastModified(now).then((_) {}, onError: (_) {}));
    return file.path;
  }

  /// The largest picture kept of [id] with a long side of at least [minEdge]
  /// px: it stands in for a size that isn't here. Never a blurred one.
  String? largest(PictureShelf shelf, String id, {required int minEdge}) {
    String? best;
    var edge = minEdge - 1;
    for (final name in _shelves[shelf]!.files.keys) {
      if (!name.startsWith(id)) continue;
      final e = _edge(name);
      if (e > edge) (best, edge) = (name, e);
    }
    return best;
  }

  /// The ids of every picture kept with a long side of at least [minEdge] px.
  Set<String> ids(PictureShelf shelf, {required int minEdge}) => {
        for (final name in _shelves[shelf]!.files.keys)
          if (_edge(name) >= minEdge) name.substring(0, name.indexOf('_')),
      };

  /// A file's name: whose picture, the size asked for (0 = not given), and
  /// how it was cut.
  static String nameOf(String id, {int? width, int? height, bool crop = false, bool blur = false}) =>
      '${id}_${width ?? 0}x${height ?? 0}_${blur ? 'blur' : crop ? 'crop' : 'fit'}';

  static int _edge(String name) {
    final parts = name.split('_');
    if (parts.length != 3 || parts[2] == 'blur') return 0;
    final [w, h] = [for (final n in parts[1].split('x')) int.tryParse(n) ?? 0];
    return w > h ? w : h;
  }

  /// Keeps [bytes] as [name]. False when it couldn't (a full disk).
  Future<bool> add(PictureShelf shelf, String name, Uint8List bytes) async {
    await open();
    if (_dir == null || bytes.isEmpty) return false;
    final s = _shelves[shelf]!;
    final emptied = _emptied;
    final file = _file(shelf, name);
    try {
      await file.parent.create(recursive: true);
      // On the disk before it has its name: displays lose power without notice.
      final part = File('${file.path}$_part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(file.path);
      if (emptied != _emptied) {
        await file.delete();
        return false;
      }
    } on FileSystemException catch (e) {
      _log.warning('couldn’t keep a picture: ${e.message} ${e.osError ?? ''}');
      return false;
    }
    s.put(name, bytes.length, DateTime.now().millisecondsSinceEpoch);
    while (s.bytes > s.cap && s.files.length > 1) {
      await drop(shelf, s.files.keys.first);
    }
    return true;
  }

  /// Forgets [name] (no room, or it can't be read).
  Future<void> drop(PictureShelf shelf, String name) async {
    _shelves[shelf]!.remove(name);
    try {
      await _file(shelf, name).delete();
    } on FileSystemException {
      // Already gone: Android emptied the cache.
    }
  }

  /// Deletes everything: the display is leaving the household.
  Future<void> clear() async {
    await open();
    final dir = _dir;
    if (dir == null) return;
    _emptied++;
    for (final s in _shelves.values) {
      s.clear();
    }
    try {
      await Directory(dir).delete(recursive: true);
    } on FileSystemException catch (e) {
      _log.warning('couldn’t delete the kept pictures: ${e.message}');
    }
  }
}

class _Shelf {
  _Shelf(this.cap);
  final int cap;

  /// (bytes, last used) by name, the longest unused first: a map keeps the
  /// order things were put in.
  final Map<String, (int, int)> files = {};
  int bytes = 0;

  void put(String name, int size, int usedMs) {
    remove(name);
    files[name] = (size, usedMs);
    bytes += size;
  }

  void remove(String name) => bytes -= files.remove(name)?.$1 ?? 0;

  void clear() {
    files.clear();
    bytes = 0;
  }
}

/// Null on the web, where the browser keeps what the Hub marks immutable.
final pictureStoreProvider = Provider<PictureStore?>(
  (ref) => kIsWeb ? null : PictureStore(() async => p.join((await getApplicationCacheDirectory()).path, 'pictures')),
);
