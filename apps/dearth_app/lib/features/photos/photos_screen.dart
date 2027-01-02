import 'dart:math' show max, min;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/display_state.dart';
import '../../app/grown_up.dart';
import '../../core/data/household.dart';
import '../../core/pictures/hub_pictures.dart';
import '../../core/providers.dart';
import 'art_pack.dart';
import 'photos_data.dart';

enum _Filter { all, favorites, hidden }

/// The pixel edge to ask the Hub for a grid thumbnail shown in a [cellWidth]
/// logical-pixel cell: the size shown, never a fixed 240 dp (SPEC §12.5).
@visibleForTesting
int photoThumbPixels(double cellWidth, double dpr) => (cellWidth * dpr).ceil();

/// Photos curation (SPEC FR-PHO-07): a grid per source with favorite and
/// hide marks that sync to every display.
class PhotosScreen extends ConsumerStatefulWidget {
  const PhotosScreen({super.key});

  @override
  ConsumerState<PhotosScreen> createState() => _PhotosScreenState();
}

class _PhotosScreenState extends ConsumerState<PhotosScreen> {
  _Filter _filter = _Filter.all;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final photos = ref.watch(photoItemsProvider);
    final items = photos.value ?? const <PhotoItem>[];
    final pictures = ref.watch(hubPicturesProvider);
    final shown = [
      for (final p in items)
        if (switch (_filter) { _Filter.all => !p.hidden, _Filter.favorites => p.favorite && !p.hidden, _Filter.hidden => p.hidden }) p,
    ];
    final cols = t.isPhone ? 3 : (MediaQuery.sizeOf(context).width > 1400 ? 6 : 4);

    return screenTid(
      'screen.photos',
      CustomScrollView(
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(t.pageMargin, t.pageMargin, t.pageMargin, t.space.md),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DPageHeader(
                    title: 'Photos',
                    subtitle: items.isEmpty ? 'Built-in art until you add photos' : '${items.where((p) => !p.hidden).length} photos',
                    actions: [
                      DButton(
                        label: 'Start frame',
                        icon: Icons.slideshow_rounded,
                        id: 'photos.start',
                        onPressed: () => ref.read(displayProvider.notifier).startScreensaver(),
                      ),
                    ],
                  ),
                  if (items.isNotEmpty) ...[
                    SizedBox(height: t.space.md),
                    DSegmented<_Filter>(
                      idPrefix: 'photos.filter',
                      options: const [(_Filter.all, 'All'), (_Filter.favorites, 'Favorites'), (_Filter.hidden, 'Hidden')],
                      value: _filter,
                      onChanged: (v) => setState(() => _filter = v),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (!photos.hasValue && photos.hasError)
            SliverToBoxAdapter(
              child: DEmptyState(
                emoji: '⚠️',
                title: 'Couldn’t load the photos',
                message: 'The photo list couldn’t be read on this device.',
                action: DButton(label: 'Try again', id: 'photos.retry', onPressed: () => ref.invalidate(allPhotoItemsProvider)),
              ),
            )
          else if (!photos.hasValue)
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: t.pageMargin),
              sliver: SliverGrid.count(
                crossAxisCount: cols,
                mainAxisSpacing: t.space.sm,
                crossAxisSpacing: t.space.sm,
                childAspectRatio: 1,
                children: [for (var i = 0; i < cols * 2; i++) const DSkeleton(height: 120)],
              ),
            )
          else if (items.isEmpty) ...[
            SliverToBoxAdapter(
              child: DEmptyState(
                emoji: '🖼️',
                title: 'Your photo frame',
                message: 'Add an Amazon Photos shared album or a NAS folder on the Hub. Until then the frame shows this art.',
                action: DButton(label: 'Add photos', tone: DButtonTone.tonal, id: 'photos.add', onPressed: () => context.go('/settings/photos')),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: t.pageMargin),
              sliver: SliverGrid.count(
                crossAxisCount: cols,
                mainAxisSpacing: t.space.sm,
                crossAxisSpacing: t.space.sm,
                childAspectRatio: 16 / 10,
                children: [
                  for (var i = 0; i < kArtCount; i++)
                    ClipRRect(
                      borderRadius: t.radius.card,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ArtScene(i),
                          const Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            height: 56,
                            child: DStillGradient(top: Color(0x00000000), bottom: Color(0x66000000)),
                          ),
                          Positioned(
                            left: t.space.sm,
                            bottom: t.space.xs,
                            child: Text(kArtTitles[i], style: t.text.caption.copyWith(color: Colors.white, fontWeight: FontWeight.w800, shadows: [if (t.elevation.blur) const Shadow(blurRadius: 6) else Shadow(color: const Color(0x80000000), offset: Offset(0, 1.5 * t.scale))])),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ] else if (pictures != null) ...[
            if (shown.isEmpty)
              SliverToBoxAdapter(
                child: DEmptyState(
                  emoji: _filter == _Filter.favorites ? '⭐' : '🙈',
                  title: _filter == _Filter.favorites ? 'No favorites yet' : 'No hidden photos',
                  message: _filter == _Filter.favorites ? 'Long-press a photo on the frame or tap one here to favorite it.' : 'Photos you hide stay out of the frame on every display.',
                  action: DButton(label: 'Show all', tone: DButtonTone.tonal, id: 'photos.filter.showall', onPressed: () => setState(() => _filter = _Filter.all)),
                ),
              )
            else
              SliverLayoutBuilder(builder: (context, constraints) {
                // The grid delegate squares each child, so its width is also
                // its height; ask the Hub for pixels at the size it is shown.
                final cell = max(0.0, (constraints.crossAxisExtent - 2 * t.pageMargin - (cols - 1) * t.space.xs) / cols);
                return SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: t.pageMargin),
                  sliver: SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: cols, mainAxisSpacing: t.space.xs, crossAxisSpacing: t.space.xs),
                    itemCount: shown.length,
                    // Keyed: a tile reused for the next photo keeps the last one's test id on the web.
                    itemBuilder: (context, i) => _Thumb(key: ValueKey(shown[i].id), photo: shown[i], pictures: pictures, cellWidth: cell),
                  ),
                );
              }),
          ] else
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: t.pageMargin),
              sliver: SliverGrid.count(
                crossAxisCount: cols,
                mainAxisSpacing: t.space.xs,
                crossAxisSpacing: t.space.xs,
                childAspectRatio: 1,
                children: [for (var i = 0; i < min(cols * 2, shown.length); i++) const DSkeleton(height: 120)],
              ),
            ),
          SliverToBoxAdapter(child: SizedBox(height: t.space.xxl)),
        ],
      ),
    );
  }
}

class _Thumb extends ConsumerWidget {
  const _Thumb({super.key, required this.photo, required this.pictures, required this.cellWidth});
  final PhotoItem photo;
  final HubPictures pictures;
  final double cellWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final sha = blobSha(photo.thumbBlob) ?? blobSha(photo.blobRef);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final px = photoThumbPixels(cellWidth, dpr);
    final label = [
      photo.takenMs == null ? 'Photo' : DateFormat('MMMM d, y').format(ref.watch(householdTimeProvider).wall(photo.takenMs!)),
      if (photo.favorite) 'favorite',
      if (photo.hidden) 'hidden',
    ].join(', ');
    return DPressable(
      id: 'photos.item.${photo.id}',
      onTap: () => _open(context, ref),
      semanticLabel: label,
      excludeSemantics: true,
      borderRadius: BorderRadius.circular(10 * t.scale),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10 * t.scale),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: photo.color == null ? t.colors.surfaceSunken : Color(photo.color!)),
            if (sha != null)
              Image(image: pictures.image(HubPicture.blob(sha, width: px, height: px, crop: true)), fit: BoxFit.cover),
            if (photo.favorite) Positioned(right: 6, top: 6, child: DEmoji('⭐', size: 24 * t.scale)),
          ],
        ),
      ),
    );
  }

  void _open(BuildContext context, WidgetRef ref) {
    final sha = blobSha(photo.blobRef);
    showDSheet<void>(
      context,
      title: photo.takenMs == null ? 'Photo' : DateFormat('MMMM d, y').format(ref.read(householdTimeProvider).wall(photo.takenMs!)),
      id: 'photos.viewer',
      builder: (sheet) {
        final t = DTheme.of(sheet);
        final w = ref.read(writerProvider);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (sha != null)
              ClipRRect(
                borderRadius: t.radius.card,
                child: Image(image: pictures.image(HubPicture.blob(sha, width: 1280, height: 1280)), fit: BoxFit.contain, height: 420 * t.scale),
              ),
            SizedBox(height: t.space.md),
            Row(
              children: [
                DButton(
                  label: photo.favorite ? 'Unfavorite' : 'Favorite',
                  emoji: '⭐',
                  tone: DButtonTone.tonal,
                  id: 'photos.viewer.favorite',
                  onPressed: () async {
                    if (!await ensureGrownUp(context, ref, reason: 'Changing favorites needs a grown-up')) return;
                    await w.upsert('photo_items', photo.id, {'favorite': !photo.favorite});
                    if (sheet.mounted) Navigator.of(sheet).pop();
                  },
                ),
                SizedBox(width: t.space.sm),
                DButton(
                  label: photo.hidden ? 'Show again' : 'Hide',
                  emoji: '🙈',
                  tone: DButtonTone.neutral,
                  id: 'photos.viewer.hide',
                  onPressed: () async {
                    if (!await ensureGrownUp(context, ref, reason: 'Hiding photos needs a grown-up')) return;
                    await w.upsert('photo_items', photo.id, {'hidden': !photo.hidden});
                    if (sheet.mounted) Navigator.of(sheet).pop();
                  },
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
