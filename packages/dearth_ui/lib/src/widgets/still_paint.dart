import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Scenery that doesn't move (a game's sky and grass, a board, a deck of
/// card backs): [painter] is painted once into an image the size of the box
/// on screen and shown from there (SPEC §12.2), again only when the painter
/// says it should repaint or the box changes size.
///
/// Impeller keeps no raster cache, so whatever is on screen is drawn again
/// on every frame anything moves. On the kitchen frame's GPU a diagonal
/// gradient over the screen, or a gradient filling a path, costs 30–60 ms
/// a frame that way: Memory Match's backdrop and card backs, Shape Sorter's
/// board and Counting Garden's hill held their games under 15 fps while a
/// card turned or a hint ring breathed. An image the same size costs what a
/// flat fill does.
///
/// Boxes with the same [shareKey] and size share one image: the caller
/// promises their painters paint the same thing. A painter that draws past
/// its box (a drop shadow) names how far in [outset]: the image is clipped
/// to the box grown by that much.
///
/// [opacity] fades the image as it is drawn (the image's own alpha, no
/// layer): a fade over a painter of many overlapping shapes would otherwise
/// need an offscreen pass the size of the box on every frame of it.
///
/// [crisp] draws the image pixel for pixel, unfiltered, for a painter with
/// text: a filtered image that lands between device pixels (a scrolled
/// list) is a little blurred, and words show it. Only for boxes that never
/// scale: under a scaling transform the image would alias.
///
/// [columns] paints the image only that many pixels wide and stretches it, for
/// a painter that is the same from left to right: see [DStillGradient].
class DStillPaint extends StatefulWidget {
  const DStillPaint({super.key, required this.painter, this.shareKey, this.outset = EdgeInsets.zero, this.opacity, this.crisp = false, this.columns}) : assert(columns == null || !crisp, 'a crisp image is never stretched');
  final CustomPainter painter;
  final Object? shareKey;
  final EdgeInsets outset;
  final Animation<double>? opacity;
  final bool crisp;
  final int? columns;

  /// Paint into images (off on the web, whose renderer keeps its own
  /// cache). The perf probes switch it to compare the two.
  static bool rasterize = !kIsWeb;

  /// Memory for images shared by [shareKey] (RGBA, 4 bytes a pixel).
  static int sharedBudgetBytes = 16 << 20;

  static final LinkedHashMap<(Object, int, int), ui.Image> _shared = LinkedHashMap();
  static int _sharedBytes = 0;

  /// Lets every shared image go (memory pressure, SPEC §12.6). A box on screen
  /// keeps its own handle, so nothing is painted again.
  static void clearShared() {
    for (final i in _shared.values) {
      i.dispose();
    }
    _shared.clear();
    _sharedBytes = 0;
  }

  @override
  State<DStillPaint> createState() => _DStillPaintState();
}

class _DStillPaintState extends State<DStillPaint> {
  /// This widget's own handle on its image (a clone, when shared).
  ui.Image? _image;
  (int, int)? _pixels;

  @override
  void didUpdateWidget(DStillPaint old) {
    super.didUpdateWidget(old);
    if (widget.shareKey != old.shareKey || widget.outset != old.outset || widget.crisp != old.crisp || widget.columns != old.columns || widget.painter.shouldRepaint(old.painter)) _drop();
  }

  @override
  void dispose() {
    _drop();
    super.dispose();
  }

  void _drop() {
    _image?.dispose();
    _image = null;
    _pixels = null;
  }

  ui.Image? _imageFor(Size size, double ratio) {
    final o = widget.outset;
    final pixels = (widget.columns ?? ((size.width + o.horizontal) * ratio).ceil(), ((size.height + o.vertical) * ratio).ceil());
    if (pixels == _pixels && _image != null) return _image;
    _drop();
    final key = widget.shareKey;
    try {
      if (key == null) {
        _image = _paint(widget.painter, size, o, pixels, widget.crisp ? ratio : null);
      } else {
        final k = (widget.crisp ? (key, ratio) : key, pixels.$1, pixels.$2);
        var shared = DStillPaint._shared.remove(k);
        if (shared == null) {
          shared = _paint(widget.painter, size, o, pixels, widget.crisp ? ratio : null);
          DStillPaint._sharedBytes += pixels.$1 * pixels.$2 * 4;
        }
        DStillPaint._shared[k] = shared; // most recently used
        while (DStillPaint._sharedBytes > DStillPaint.sharedBudgetBytes && DStillPaint._shared.length > 1) {
          final oldest = DStillPaint._shared.keys.first;
          DStillPaint._sharedBytes -= oldest.$2 * oldest.$3 * 4;
          DStillPaint._shared.remove(oldest)!.dispose();
        }
        _image = shared.clone();
      }
    } on Object {
      return null;
    }
    _pixels = pixels;
    return _image;
  }

  /// A [crisp] image is painted at exactly [ratio] (its last pixel row and
  /// column partly empty), so it can be drawn one image pixel to one device
  /// pixel; otherwise the box is stretched over the whole image.
  static ui.Image _paint(CustomPainter painter, Size size, EdgeInsets outset, (int, int) pixels, double? ratio) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..scale(ratio ?? pixels.$1 / (size.width + outset.horizontal), ratio ?? pixels.$2 / (size.height + outset.vertical))
      ..translate(outset.left, outset.top);
    painter.paint(canvas, size);
    final picture = recorder.endRecording();
    // Synchronous: drawn on the GPU when first shown, never a blank frame.
    final image = picture.toImageSync(pixels.$1, pixels.$2);
    picture.dispose();
    return image;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final size = box.biggest;
        final image = DStillPaint.rasterize && size.isFinite && !size.isEmpty ? _imageFor(size, MediaQuery.devicePixelRatioOf(context)) : null;
        if (image == null) {
          final paint = CustomPaint(isComplex: true, painter: widget.painter, size: size.isFinite ? size : Size.zero);
          return widget.opacity == null ? paint : FadeTransition(opacity: widget.opacity!, child: paint);
        }
        final o = widget.outset;
        if (widget.crisp) {
          final ratio = MediaQuery.devicePixelRatioOf(context);
          final raw = RawImage(image: image, width: image.width / ratio, height: image.height / ratio, fit: BoxFit.fill, filterQuality: FilterQuality.none, opacity: widget.opacity);
          return SizedBox.fromSize(
            size: size,
            child: Stack(clipBehavior: Clip.none, children: [Positioned(left: -o.left, top: -o.top, child: raw)]),
          );
        }
        final raw = RawImage(image: image, width: size.width + o.horizontal, height: size.height + o.vertical, fit: BoxFit.fill, filterQuality: FilterQuality.low, opacity: widget.opacity);
        if (o == EdgeInsets.zero) return raw;
        return SizedBox.fromSize(
          size: size,
          child: Stack(clipBehavior: Clip.none, children: [Positioned(left: -o.left, top: -o.top, child: raw)]),
        );
      });
}

/// A gradient from [top] to [bottom] filling its box, from an image one pixel
/// wide: 4 KB at 1080p where the whole box would be 8 MB. Behind something
/// large that moves, give it a `RepaintBoundary` (the web paints it live).
class DStillGradient extends StatelessWidget {
  const DStillGradient({super.key, required this.top, required this.bottom});
  final Color top, bottom;

  @override
  Widget build(BuildContext context) => DStillPaint(painter: _TopToBottom(top, bottom), shareKey: (DStillGradient, top, bottom), columns: 1);
}

class _TopToBottom extends CustomPainter {
  const _TopToBottom(this.top, this.bottom);
  final Color top, bottom;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    canvas.drawRect(box, Paint()..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [top, bottom]).createShader(box));
  }

  @override
  bool shouldRepaint(_TopToBottom old) => old.top != top || old.bottom != bottom;
}
