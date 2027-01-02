import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../shared/recipe_visual.dart';
import 'meal_ops.dart';
import 'meals_data.dart';

/// The test id of a recipe tile: provider recipes by their source id, so
/// specs can name catalog recipes (`recipe.chicken-tacos`).
String recipeTileId(RecipeData r) => 'recipe.${r.sourceId ?? r.id}';

/// "30 min · Mexican · 😋"
String recipeMeta(RecipeData r, {double? rating}) => [
      if (r.minutes != null) formatDuration(r.minutes!),
      if (r.cuisine != null && r.cuisine!.isNotEmpty) r.cuisine!,
      if (rating != null) ratingFace(rating),
    ].join(' · ');

/// The face closest to a mean rating.
String ratingFace(double mean) {
  var best = kRatingFaces.first;
  for (final f in kRatingFaces) {
    if ((f.$1 - mean).abs() < (best.$1 - mean).abs()) best = f;
  }
  return best.$2;
}

/// A recipe card (SPEC FR-RCP-05): picture, title, time, cuisine, family
/// rating and an optional plan badge ("Uses your cilantro · adds 2 items").
///
/// The card is one image, painted once and shared across scrolls (SPEC
/// §12.2): drawn live, its surface, shadow, emoji tile and words cost the
/// Meals scroll about 30 ms of raster a frame on the frame emulator. Only a
/// photo stays live, over the tile it covers once loaded.
class RecipeTile extends ConsumerWidget {
  const RecipeTile({super.key, required this.recipe, this.badge, this.onTap, this.imageHeight});
  final RecipeData recipe;
  final String? badge;
  final VoidCallback? onTap;
  final double? imageHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final local = ref.watch(localRecipesProvider.select((m) => m.value == null ? null : localRowOf(m.value!, recipe)));
    final rating = ref.watch(familyRatingProvider.select((m) => m[local?.id ?? localRecipeId(recipe)]));
    final meta = recipeMeta(recipe, rating: rating);
    final height = imageHeight ?? 120 * t.scale;
    final imageRadius = BorderRadius.circular(t.radius.s);
    final emoji = recipeEmojiOf(local, recipe, recipe.title);
    final base = DefaultTextStyle.of(context).style;
    final face = _CardFace(
      color: t.colors.surfaceRaised,
      radius: t.radius.card,
      shadow: t.colors.isDark ? null : t.elevation.e1.first,
      border: t.colors.isDark ? t.colors.outline : null,
      pad: t.space.sm,
      gap: t.space.sm,
      badgeGap: t.space.xs,
      imageHeight: height,
      imageRadius: imageRadius,
      tile: recipeTileColors(t, recipe.title),
      // The web draws its emoji live: its emoji font arrives late.
      emoji: DStillPaint.rasterize ? emoji : null,
      title: recipe.title,
      titleStyle: base.merge(t.text.bodyStrong),
      meta: meta,
      metaStyle: base.merge(t.text.caption),
      badge: badge,
      badgeStyle: base.merge(t.text.caption.copyWith(color: t.colors.accent, fontWeight: FontWeight.w700)),
      textScaler: MediaQuery.textScalerOf(context),
    );
    // The words are painted into the card; these unpainted copies lay it
    // out as before and keep the words for the tests.
    Widget hidden(String text, TextStyle style, int lines) => Opacity(opacity: 0, child: Text(text, style: style, maxLines: lines, overflow: TextOverflow.ellipsis));
    return DPressable(
      id: recipeTileId(recipe),
      semanticLabel: [recipe.title, meta, ?badge].where((s) => s.isNotEmpty).join(', '),
      excludeSemantics: true,
      borderRadius: t.radius.card,
      // No press scale or fade: cards sit in scrolling rows, where every
      // scroll begins with a pointer-down on one (AGENTS rule 8), and a
      // scaled image would blur its words. Opening the recipe is the feedback.
      pressFeedback: false,
      onTap: onTap,
      child: Stack(
        children: [
          Positioned.fill(child: DStillPaint(painter: face, shareKey: face.key, outset: face.outset, crisp: true)),
          Padding(
            padding: EdgeInsets.all(face.pad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: height,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (face.emoji == null) Center(child: DEmoji(emoji, size: recipeTileEmojiSize(height))),
                      RecipeVisual(recipe: local, data: recipe, title: recipe.title, height: height, radius: imageRadius, photoOnly: true),
                    ],
                  ),
                ),
                SizedBox(height: face.gap),
                hidden(recipe.title, t.text.bodyStrong, 2),
                if (meta.isNotEmpty) hidden(meta, t.text.caption, 1),
                if (badge != null) ...[
                  SizedBox(height: face.badgeGap),
                  hidden(badge!, face.badgeStyle, 2),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A recipe card's picture: its raised surface and shadow (an outline in the
/// dark), the photo-less tile with its emoji, then title, meta and badge,
/// laid out as the card's own (hidden) widgets are.
class _CardFace extends CustomPainter {
  _CardFace({
    required this.color,
    required this.radius,
    required this.shadow,
    required this.border,
    required this.pad,
    required this.gap,
    required this.badgeGap,
    required this.imageHeight,
    required this.imageRadius,
    required this.tile,
    required this.emoji,
    required this.title,
    required this.titleStyle,
    required this.meta,
    required this.metaStyle,
    required this.badge,
    required this.badgeStyle,
    required this.textScaler,
  }) : super(repaint: PaintingBinding.instance.systemFonts); // the web's fonts arrive late

  final Color color;
  final BorderRadius radius;
  final BoxShadow? shadow;
  final Color? border;
  final double pad, gap, badgeGap, imageHeight;
  final BorderRadius imageRadius;
  final (Color, Color) tile;
  final String? emoji;
  final String title;
  final TextStyle titleStyle;
  final String meta;
  final TextStyle metaStyle;
  final String? badge;
  final TextStyle badgeStyle;
  final TextScaler textScaler;

  /// Cards that paint the same share one image.
  Object get key => (
        'recipe.card',
        (color, radius, shadow, border, pad, gap, badgeGap, imageHeight, imageRadius, tile),
        (emoji, title, titleStyle, meta, metaStyle, badge, badgeStyle, textScaler),
      );

  /// How far the shadow reaches past the card.
  EdgeInsets get outset {
    final s = shadow;
    if (s == null) return EdgeInsets.zero;
    final reach = s.blurSigma * 3 + s.spreadRadius, d = s.offset;
    return EdgeInsets.fromLTRB(math.max(0, reach - d.dx), math.max(0, reach - d.dy), math.max(0, reach + d.dx), math.max(0, reach + d.dy));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final card = radius.toRRect(Offset.zero & size);
    final s = shadow;
    if (s != null) canvas.drawRRect(card.shift(s.offset).inflate(s.spreadRadius), s.toPaint());
    canvas.drawRRect(card, Paint()..color = color);
    final b = border;
    if (b != null) {
      canvas.drawRRect(
        card.deflate(0.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = b,
      );
    }
    final width = size.width - 2 * pad;
    paintRecipeTile(canvas, Rect.fromLTWH(pad, pad, width, imageHeight), imageRadius, tile, emoji: emoji);
    var y = pad + imageHeight + gap;
    for (final (text, style, lines, before) in [
      (title, titleStyle, 2, 0.0),
      if (meta.isNotEmpty) (meta, metaStyle, 1, 0.0),
      if (badge != null) (badge!, badgeStyle, 2, badgeGap),
    ]) {
      y += before;
      final p = TextPainter(text: TextSpan(text: text, style: style), textDirection: TextDirection.ltr, maxLines: lines, ellipsis: '…', textScaler: textScaler)
        ..layout(maxWidth: math.max(0, width));
      p.paint(canvas, Offset(pad, y));
      y += p.height;
      p.dispose();
    }
  }

  @override
  bool shouldRepaint(_CardFace old) => old.key != key;
}

/// A horizontal row of recipe tiles under a section title.
class RecipeRow extends StatelessWidget {
  const RecipeRow({super.key, required this.recipes, required this.onOpen, this.badges = const {}, this.tileWidth});
  final List<RecipeData> recipes;
  final void Function(RecipeData r) onOpen;
  final Map<String, String> badges;
  final double? tileWidth;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final w = tileWidth ?? (t.isPhone ? 168 : 220) * t.scale;
    // Each row is a scroll-stable layer: the vertical Discover scroll moves
    // it without repainting every tile's still-painted card face on T1/web.
    return RepaintBoundary(
      child: SizedBox(
        height: w * 0.55 + 120 * t.scale + (badges.isEmpty ? 0 : 36 * t.scale),
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: recipes.length,
          separatorBuilder: (_, _) => SizedBox(width: t.space.sm),
          itemBuilder: (context, i) => SizedBox(
            width: w,
            child: RecipeTile(recipe: recipes[i], badge: badges[recipes[i].id], imageHeight: w * 0.55, onTap: () => onOpen(recipes[i])),
          ),
        ),
      ),
    );
  }
}
