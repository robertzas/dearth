import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show catalogPhotoUrl;
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/pictures/hub_pictures.dart';
import '../core/pictures/picture_store.dart';
import '../core/providers.dart';
import '../core/sync/hub_api.dart';

/// A recipe's photo (Hub blob or proxied URL, decoded at display size;
/// SPEC §12.5) or, without one, its emoji on a warm food-toned gradient
/// (painted once into an image: a gradient filled on every frame of a scroll
/// is the slow kind on the frame's GPU, SPEC §12.2).
class RecipeVisual extends ConsumerWidget {
  const RecipeVisual({super.key, this.recipe, this.data, required this.title, required this.height, this.radius, this.photoOnly = false});

  /// A local recipe row, or [data] for a recipe that isn't local yet
  /// (search and discover results).
  final Recipe? recipe;
  final RecipeData? data;
  final String title;
  final double height;
  final BorderRadius? radius;

  /// Only the photo, nothing while it loads or without one: for a recipe
  /// card that paints the emoji tile under it itself.
  final bool photoOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final r = radius ?? t.radius.card;
    final pictures = ref.watch(hubPicturesProvider);
    // Tests stay offline: no photos from other sites.
    final remote = !ref.watch(envProvider).e2e;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return SizedBox(
      height: height,
      child: LayoutBuilder(builder: (context, box) {
        final w = (box.maxWidth.isFinite ? box.maxWidth : 600) * dpr;
        // A catalog recipe saved before the catalog had photos finds its own.
        final link = recipe?.imageUrl ?? data?.imageUrl ?? (recipe?.source == 'catalog' ? catalogPhotoUrl(recipe?.sourceId) : null);
        final image = _image(recipe?.imageBlob ?? data?.imageBlob, remote ? link : null, pictures, w.round());
        final Widget fallback = photoOnly ? const SizedBox.shrink() : _EmojiTile(emoji: recipeEmojiOf(recipe, data, title), seed: title, radius: r);
        if (image == null) return fallback;
        return ClipRRect(
          borderRadius: r,
          child: Image(
            image: image,
            fit: BoxFit.cover,
            width: double.infinity,
            height: height,
            errorBuilder: (_, _, _) => fallback,
            frameBuilder: (context, child, frame, sync) => sync || frame != null ? child : fallback,
          ),
        );
      }),
    );
  }

  static ImageProvider? _image(String? blob, String? u, HubPictures? pictures, int width) {
    final sha = blobSha(blob);
    if (sha != null && pictures != null) return pictures.image(HubPicture.blob(sha, width: width, shelf: PictureShelf.recipes));
    if (u == null || u.isEmpty) return null;
    return pictures != null ? pictures.image(HubPicture.linked(u, width: width)) : ResizeImage(NetworkImage(u), width: width);
  }
}

/// The emoji of a local recipe row, or of [data] for one that isn't local.
String recipeEmojiOf(Recipe? recipe, RecipeData? data, String title) =>
    data != null && recipe == null ? recipeEmojiFor(data.tags, data.category, title) : recipeEmoji(recipe, title);

/// A recipe's emoji: a tag that is an emoji, else one by category/title.
String recipeEmoji(Recipe? r, String title) => recipeEmojiFor(decodeStringList(r?.tags), r?.category, title);

String recipeEmojiFor(List<String> tags, String? category, String title) {
  for (final tag in tags) {
    if (tag.isNotEmpty && tag.runes.first > 0x2000) return tag;
  }
  final s = '${category ?? ''} $title'.toLowerCase();
  const map = {
    'pizza': '🍕', 'taco': '🌮', 'burrito': '🌯', 'pasta': '🍝', 'spaghetti': '🍝', 'noodle': '🍜', 'soup': '🥣', //
    'salad': '🥗', 'curry': '🍛', 'rice': '🍚', 'salmon': '🐟', 'fish': '🐟', 'chicken': '🍗', 'burger': '🍔',
    'pancake': '🥞', 'egg': '🍳', 'breakfast': '🥞', 'dessert': '🍰', 'cake': '🍰', 'cookie': '🍪', 'sandwich': '🥪',
    'steak': '🥩', 'beef': '🥩', 'pork': '🥓', 'shrimp': '🍤', 'sushi': '🍣', 'out': '🍽️', 'leftover': '🥡',
  };
  for (final e in map.entries) {
    if (s.contains(e.key)) return e.value;
  }
  return '🍽️';
}

/// The two colours of a photo-less recipe tile: the same pair for a title on
/// every display, toned down in the dark.
(Color, Color) recipeTileColors(DTheme t, String seed) {
  var (a, b) = _EmojiTile._palettes[_EmojiTile.paletteOf(seed)];
  if (t.colors.isDark) (a, b) = (Color.lerp(a, t.colors.surfaceRaised, 0.75)!, Color.lerp(b, t.colors.surfaceRaised, 0.7)!);
  return (a, b);
}

/// Paints a photo-less recipe tile into [rect]: its gradient, top-left to
/// bottom-right, and [emoji] (if given) at the size the tile shows it.
void paintRecipeTile(Canvas canvas, Rect rect, BorderRadius radius, (Color, Color) colors, {String? emoji}) {
  final shader = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [colors.$1, colors.$2]).createShader(rect);
  canvas.drawRRect(radius.toRRect(rect), Paint()..shader = shader);
  if (emoji == null) return;
  final p = TextPainter(text: TextSpan(text: emoji, style: EmojiImages.style(recipeTileEmojiSize(rect.height))), textDirection: TextDirection.ltr, maxLines: 1)..layout();
  p.paint(canvas, rect.center - Offset(p.width / 2, p.height / 2));
  p.dispose();
}

/// The emoji's size on a tile [height] tall.
double recipeTileEmojiSize(double height) => height * 0.62;

class _EmojiTile extends StatelessWidget {
  const _EmojiTile({required this.emoji, required this.seed, required this.radius});
  final String emoji;
  final String seed;
  final BorderRadius radius;

  static const _palettes = [
    (Color(0xFFFFE3C2), Color(0xFFFFB98A)),
    (Color(0xFFFFF0B3), Color(0xFFFFCF6B)),
    (Color(0xFFDDF3D2), Color(0xFFA9DB8E)),
    (Color(0xFFFFD6D1), Color(0xFFF59C8F)),
    (Color(0xFFE7DEFF), Color(0xFFBBA6F5)),
    (Color(0xFFD5ECFF), Color(0xFF9CCBF5)),
  ];

  /// The same palette for a title on every platform (`String.hashCode`
  /// differs between the web and the VM).
  static int paletteOf(String seed) => seed.codeUnits.fold(0, (h, c) => (h * 31 + c) & 0x3fffffff) % _palettes.length;

  @override
  Widget build(BuildContext context) {
    final colors = recipeTileColors(DTheme.of(context), seed);
    return LayoutBuilder(builder: (context, box) {
      final size = recipeTileEmojiSize(box.maxHeight.isFinite ? box.maxHeight : 120);
      return Stack(
        children: [
          // Same-sized tiles of one palette share one image.
          Positioned.fill(child: DStillPaint(painter: _TilePainter(colors, radius), shareKey: ('recipe-tile', colors, radius))),
          Center(child: DEmoji(emoji, size: size)),
        ],
      );
    });
  }
}

/// A tile's rounded gradient, top-left to bottom-right.
class _TilePainter extends CustomPainter {
  const _TilePainter(this.colors, this.radius);
  final (Color, Color) colors;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) => paintRecipeTile(canvas, Offset.zero & size, radius, colors);

  @override
  bool shouldRepaint(_TilePainter old) => old.colors != colors || old.radius != radius;
}
