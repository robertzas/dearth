import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import '../sync/hub_api.dart';
import 'picture_store.dart';

/// A picture to ask the Hub for, at the size it is shown (SPEC §12.5).
@immutable
class HubPicture {
  /// A blob: a family photo, a face, a recipe's own picture.
  const HubPicture.blob(this.id, {this.width, this.height, this.crop = false, bool? fill, this.shelf = PictureShelf.photos})
      : link = null,
        blur = false,
        fill = fill ?? crop;

  /// The Hub's blurred copy of a photo, for behind one that doesn't fill the
  /// screen (FR-SSV-04).
  const HubPicture.backdrop(this.id)
      : width = 640,
        height = null,
        crop = false,
        fill = false,
        blur = true,
        link = null,
        shelf = PictureShelf.photos;

  /// A picture on another site, through the Hub's proxy.
  HubPicture.linked(String this.link, {this.width, this.height, this.shelf = PictureShelf.recipes})
      : id = crypto.sha256.convert(utf8.encode(link)).toString(),
        crop = false,
        fill = false,
        blur = false;

  /// The blob's sha, or the link's.
  final String id;
  final String? link;

  /// The size asked for, in pixels.
  final int? width, height;

  /// Cut to exactly [width] × [height] by the Hub, else scaled to fit inside.
  final bool crop;
  final bool blur;

  /// Shown filling [width] × [height] with the rest cut off, so a picture the
  /// Hub didn't size is decoded large enough to cover it.
  final bool fill;
  final PictureShelf shelf;

  String get name => PictureStore.nameOf(id, width: width, height: height, crop: crop, blur: blur);

  /// The size to decode a [w] × [h] picture at: as large as it is shown, and
  /// never enlarged. The Hub sizes pictures already, so this only matters
  /// where it can't: the Hub built into the app has no libvips and sends the
  /// original (SPEC §7.2), 48 MB decoded for a 12 MP photo.
  ui.TargetImageSize decodeSize(int w, int h) {
    // The Hub makes its blur from a 96 px thumbnail. An original in its place
    // is decoded as small, and stretched over the screen it blurs too.
    final (boxW, boxH) = blur ? (96, 96) : (width, height);
    final sx = boxW == null ? null : boxW / w;
    final sy = boxH == null ? null : boxH / h;
    final scale = sx == null || sy == null ? sx ?? sy ?? 1.0 : (fill ? math.max(sx, sy) : math.min(sx, sy));
    if (scale >= 1) return const ui.TargetImageSize();
    return ui.TargetImageSize(width: math.max(1, (w * scale).round()), height: math.max(1, (h * scale).round()));
  }

  @override
  bool operator ==(Object other) => other is HubPicture && other.name == name && other.fill == fill && other.shelf == shelf;

  @override
  int get hashCode => Object.hash(name, fill, shelf);
}

/// What came of [HubPictures.keep].
enum Kept {
  /// On this device's disk.
  yes,

  /// The Hub sent it, but the disk wouldn't take it.
  unsaved,

  /// The Hub has no such picture.
  missing,

  /// The Hub couldn't be asked.
  away,
}

/// Every picture that comes from the Hub, the same way everywhere: from this
/// device's disk, else from the Hub (and kept), else with the Hub away any
/// size of it that is on the disk. Decoded at the size it is shown.
class HubPictures {
  HubPictures(this._api, this._store, {this.retryAfter = const Duration(minutes: 1)});

  final HubApi _api;

  /// Null where pictures aren't kept: see [hubPicturesProvider].
  final PictureStore? _store;

  /// How long after a failed call the Hub counts as away. Meanwhile a picture
  /// that has a stand-in doesn't wait for another call to time out.
  final Duration retryAfter;
  final Stopwatch _sinceFailure = Stopwatch();
  final Map<String, Future<({Uint8List bytes, Future<bool> saved})>> _fetching = {};

  bool get keeps => _store != null;

  bool get _away => _sinceFailure.isRunning && _sinceFailure.elapsed < retryAfter;

  ImageProvider image(HubPicture picture) => kIsWeb ? NetworkImage('${_url(picture)}') : _HubImage(this, picture);

  /// Whether [picture] is on this device already, once anything was asked for.
  bool has(HubPicture picture) => _store?.has(picture.shelf, picture.name) ?? false;

  /// The photos kept at a size worth showing [edge] px large.
  Set<String> keptPhotos({required int edge}) => _store?.ids(PictureShelf.photos, minEdge: edge ~/ 2) ?? const {};

  /// Fetches [picture] onto the disk unless it is there, without decoding it.
  Future<Kept> keep(HubPicture picture) async {
    final store = _store;
    if (store == null) return Kept.unsaved;
    await store.open();
    if (has(picture)) return Kept.yes;
    if (_away) return Kept.away;
    try {
      return await (await _fetch(picture)).saved ? Kept.yes : Kept.unsaved;
    } on HubApiException catch (e) {
      return e.status == 400 || e.status == 404 ? Kept.missing : Kept.away;
    }
  }

  Uri _url(HubPicture p) => p.link == null
      ? _api.blobUrl(p.id, width: p.width, height: p.height, cover: p.crop, blur: p.blur)
      : _api.imageProxy(p.link!, width: p.width, height: p.height, cover: p.crop);

  /// The bytes from the Hub. A picture wanted again before it is on the disk
  /// is the same fetch.
  Future<({Uint8List bytes, Future<bool> saved})> _fetch(HubPicture p) {
    final running = _fetching[p.name];
    if (running != null) return running;
    final got = _fetching[p.name] = _download(p);
    unawaited(got.then((g) => g.saved).then((_) {}, onError: (_) {}).whenComplete(() {
      _fetching.remove(p.name);
    }));
    return got;
  }

  Future<({Uint8List bytes, Future<bool> saved})> _download(HubPicture p) async {
    try {
      final (bytes, mime) = await _api.pictureBytes(_url(p));
      _sinceFailure
        ..stop()
        ..reset();
      return (bytes: bytes, saved: _whole(bytes, mime) ? _store?.add(p.shelf, p.name, bytes) ?? Future.value(false) : Future.value(false));
    } on HubApiException catch (e) {
      // A recipe site that fails comes back as the Hub's own error.
      if (e.isNetwork || (e.status >= 500 && p.link == null)) {
        _sinceFailure
          ..reset()
          ..start();
      }
      rethrow;
    }
  }

  /// A JPEG cut short still decodes, grey from there on, and one kept is kept
  /// for good. The Hub can send one while it is still writing the file.
  static bool _whole(Uint8List b, String mime) => mime != 'image/jpeg' || (b.length > 4 && b[b.length - 2] == 0xFF && b[b.length - 1] == 0xD9);

  Future<ui.Codec> _load(HubPicture p, ImageDecoderCallback decode) async {
    final store = _store;
    await store?.open();
    Future<ui.Codec?> fromDisk(String? name) async {
      final path = name == null ? null : store?.use(p.shelf, name);
      if (path == null) return null;
      try {
        return await decode(await ui.ImmutableBuffer.fromFilePath(path), getTargetSize: p.decodeSize);
      } on Object {
        await store!.drop(p.shelf, name!);
        return null;
      }
    }

    String? standIn() => store?.largest(p.shelf, p.id, minEdge: math.max(p.width ?? 0, p.height ?? 0) ~/ 2);
    final here = await fromDisk(p.name) ?? (_away ? await fromDisk(standIn()) : null);
    if (here != null) return here;
    try {
      final bytes = (await _fetch(p)).bytes;
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes), getTargetSize: p.decodeSize);
    } on HubApiException {
      final other = await fromDisk(standIn());
      if (other == null) rethrow;
      return other;
    }
  }
}

/// Null without a Hub. Pictures are kept on disk only where that saves asking
/// for them again: not on the web (the browser does it), nor with the Hub
/// built into the app, whose own files are on this disk already.
final hubPicturesProvider = Provider<HubPictures?>((ref) {
  final api = ref.watch(hubApiProvider);
  if (api == null) return null;
  final solo = ref.watch(sessionProvider.select((s) => s.isSolo));
  return HubPictures(api, solo ? null : ref.watch(pictureStoreProvider));
});

/// Equal for one picture at one size, whatever the device's token: pairing
/// again changes nothing on screen.
class _HubImage extends ImageProvider<_HubImage> {
  const _HubImage(this._pictures, this._picture);
  final HubPictures _pictures;
  final HubPicture _picture;

  @override
  Future<_HubImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_HubImage key, ImageDecoderCallback decode) => MultiFrameImageStreamCompleter(
        codec: key._load(decode),
        scale: 1,
        debugLabel: key._picture.name,
      );

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    try {
      return await _pictures._load(_picture, decode);
    } on Object {
      // A failure isn't remembered: the next one to ask tries again.
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) => other is _HubImage && other._picture == _picture;

  @override
  int get hashCode => _picture.hashCode;

  @override
  String toString() => 'HubImage(${_picture.name})';
}
