import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/grown_up.dart';
import '../../app/router.dart';
import '../../core/data/household.dart';
import '../../core/providers.dart';
import '../../shared/face_photo.dart';
import 'game_host.dart';
import 'games/compare.dart';
import 'games/creature.dart';
import 'games/dots_pictures.dart';
import 'games/lettermonster.dart';
import 'games/registry.dart';
import 'games/wordpop.dart';
import 'toybox_data.dart';

/// Each game's tile color: the launcher is read by picture and color, so no
/// two games share a hue — a kid finds "the sunshine one" before she can read
/// "Counting Garden". A test keeps one entry per catalog game.
const Map<String, Color> kGameHues = {
  'bubbles': Color(0xFF4FB3F6),
  'paint': Color(0xFFF06BA8),
  'coloring': Color(0xFFFF9F43),
  'farm': Color(0xFF5CC46B),
  'shapes': Color(0xFF9C6ADE),
  'music': Color(0xFF2EC4B6),
  'jigsaw': Color(0xFF4C7BF4),
  'memory': Color(0xFF7067E8),
  'monster': Color(0xFFEF6B5C),
  'counting': Color(0xFFF5B800),
  'patterns': Color(0xFF19A7CE),
  'oddone': Color(0xFFEC6A96),
  'shadows': Color(0xFF7D8CA3),
  'sizes': Color(0xFF58A55C),
  'mazes': Color(0xFFE08632),
  'stories': Color(0xFFB23A68),
  'sudoku': Color(0xFF5058A8),
  'differences': Color(0xFF97B43C),
  'letters': Color(0xFFE8445C),
  'rhymes': Color(0xFFA64AC9),
  'ispy': Color(0xFF2D9BF0),
  'tracing': Color(0xFFFFAE42),
  'numbers': Color(0xFF2F6FE0),
  'breathe': Color(0xFF57C4AD),
  'creature': Color(0xFF0E9594),
  'dots': Color(0xFF4441A9),
  'biglittle': Color(0xFFC63A6B),
  'hop': Color(0xFF43A94C),
  'spell': Color(0xFF845EC2),
  'hear': Color(0xFFEE7B30),
  'sight': Color(0xFFDE4B33),
  'balance': Color(0xFFFFD23F),
  'compare': Color(0xFF2FA67A),
  'zoo': Color(0xFFA0522D),
  'tally': Color(0xFF2F5D50),
  'hundred': Color(0xFF1E6091),
  'freeze': Color(0xFFE040FB),
  'sequencer': Color(0xFF3A0CA3),
  'dressup': Color(0xFF6D597A),
  'whosthat': Color(0xFFFF8FAB),
  'storytime': Color(0xFFE0A458),
  'cookies': Color(0xFF9E2A2B),
  'lettermonster': Color(0xFF606C38),
  'busstop': Color(0xFF2B2D42),
  'wordpop': Color(0xFF80B918),
  'rocket': Color(0xFF141844),
  'train': Color(0xFFD00000),
  'fishing': Color(0xFF0096C7),
  'lettercreature': Color(0xFFFF5D8F),
  'creaturecount': Color(0xFF6A4C93),
  'snacksnap': Color(0xFFE8985E),
  'fingers': Color(0xFF53C125),
  'race': Color(0xFF41D87B),
  'beads': Color(0xFFD8D841),
  'share': Color(0xFFD841BA),
  'dice': Color(0xFF0FA3B1),
  'tower': Color(0xFFE76F51),
  'drums': Color(0xFF8E5572),
  'peekaboo': Color(0xFF52B788),
  'castle': Color(0xFF7414E8),
  'caterpillar': Color(0xFFA7E05F),
  'mixer': Color(0xFF5E7CE2),
};

/// The Toybox (SPEC §10.8, FR-TOY-01): big picture tiles of the games that
/// suit the kid playing, "new!" on the ones they haven't opened, the time
/// left today, and a grown-up corner for the settings. A kid surface:
/// nothing on it changes or deletes anything (AGENTS.md rule 9).
class ToyboxScreen extends ConsumerWidget {
  const ToyboxScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final kid = ref.watch(toyboxKidProvider);
    final kids = ref.watch(kidsProvider);
    if (kid == null) {
      return screenTid(
        'screen.toybox',
        const Center(
          child: DEmptyState(id: 'toybox.nokids', emoji: '🧸', title: 'No kids yet', message: 'Add a kid in Settings → People, and their Toybox opens here.'),
        ),
      );
    }
    final time = ref.watch(toyboxTimeProvider(kid.id));
    return screenTid(
      'screen.toybox',
      Padding(
        padding: EdgeInsets.fromLTRB(t.pageMargin, t.pageMargin, t.pageMargin, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                ProfileAvatar(kid, size: 56 * t.scale),
                SizedBox(width: t.space.md),
                Expanded(child: tid('toybox.title', Text('${kid.name}’s Toybox', style: t.text.h2, maxLines: 1, overflow: TextOverflow.ellipsis))),
                if (time.minutesLeft != null && time.open) ...[
                  tid('toybox.timeleft', _Chip(text: '⏳ ${time.minutesLeft} min')),
                  SizedBox(width: t.space.sm),
                ],
                const _GrownUpCorner(),
              ],
            ),
            if (kids.length > 1) ...[
              SizedBox(height: t.space.sm),
              Align(
                alignment: Alignment.centerLeft,
                child: DSegmented<String>(
                  idPrefix: 'toybox.kid',
                  options: [for (final k in kids) (k.id, k.name)],
                  value: kid.id,
                  onChanged: (id) => chooseToyboxKid(ref, id),
                ),
              ),
            ],
            SizedBox(height: t.gutter),
            Expanded(child: time.open ? _Grid(kid: kid) : _Sleeping(why: time.why)),
          ],
        ),
      ),
    );
  }
}

class _Grid extends ConsumerWidget {
  const _Grid({required this.kid});
  final Profile kid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    // Catalog entries without a playfield yet stay hidden until they land.
    final games = [for (final g in ref.watch(kidGamesProvider(kid.id))) if (kGameBuilders.containsKey(g.id)) g];
    final seen = ref.watch(seenGamesProvider(kid.id)).value;
    if (games.isEmpty) {
      return const DEmptyState(id: 'toybox.empty', emoji: '🧸', title: 'All the games are off', message: 'A grown-up can switch them on in the Toybox settings.');
    }
    return LayoutBuilder(builder: (context, box) {
      final gap = t.space.md;
      // Square tiles about 190 dp (scaled) across, six at most: six on a
      // landscape wall, four on a portrait one, two on a phone.
      final cols = (box.maxWidth / (190 * t.scale)).floor().clamp(2, 6);
      // A lazy grid (SPEC §12.3): only the visible tiles build and paint, and
      // each gets its own repaint boundary, so scrolling doesn't re-paint the
      // whole launcher on the frame's GPU (a Wrap in a SingleChildScrollView
      // measured 14 fps there).
      return GridView.builder(
        padding: EdgeInsets.only(bottom: t.pageMargin),
        addAutomaticKeepAlives: false,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          crossAxisSpacing: gap,
          mainAxisSpacing: gap,
        ),
        itemCount: games.length,
        itemBuilder: (context, i) {
          final g = games[i];
          return _Tile(game: g, kid: kid, size: (box.maxWidth - gap * (cols - 1)) / cols, isNew: seen != null && !seen.contains(g.id));
        },
      );
    });
  }
}

class _Tile extends ConsumerWidget {
  const _Tile({required this.game, required this.kid, required this.size, required this.isNew});
  final GameInfo game;
  final Profile kid;
  final double size;
  final bool isNew;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final level = ref.watch(gameLevelProvider((kid.id, game.id)));
    final icon = GameIcon.painterFor(game, t);
    final hue = kGameHues[game.id] ?? t.colors.accent;
    final face = _TileFace(
      hue: hue,
      radius: t.radius.l,
      shadow: t.elevation.e1.single,
      title: game.title,
      // The title keeps its size relative to the tile (26 on a 310 tile).
      titleStyle: t.text.title.copyWith(color: inkOnColor(hue), fontWeight: FontWeight.w800, fontSize: math.min(t.text.title.fontSize!, size * 0.084)),
      textScaler: MediaQuery.textScalerOf(context),
      // On the web the emoji stays text, drawn when its font arrives.
      emoji: DStillPaint.rasterize && icon == null ? game.emoji : null,
      icon: icon,
      levels: game.levels,
      level: level,
      isNew: isNew,
      chipColor: t.colors.surfaceRaised,
      chipStyle: _Chip.style(t, dense: true),
      scale: t.scale,
      inset: t.space.sm,
    );
    final tile = DPressable(
      id: 'toybox.game.${game.id}',
      semanticLabel: game.title,
      excludeSemantics: true,
      borderRadius: BorderRadius.circular(t.radius.l),
      // No press fade/scale: opening the game is the feedback, and an
      // opacity layer at every scroll start is what made dragging stutter
      // on the frame (AGENTS rule 8).
      pressFeedback: false,
      onTap: () => openGame(context, ref, game, kid),
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          children: [
            // The whole tile is one image, painted once and shared across
            // scrolls (SPEC §12.2): drawn live, its title and "New!" chip
            // were most of the launcher's raster time while it scrolled (on
            // the frame emulator raster p90 89 → 55 ms). Unfiltered, so its
            // words stay sharp between device pixels.
            Positioned.fill(child: DStillPaint(painter: face, shareKey: face.key, outset: face.outset, crisp: true)),
            if (face.icon == null && face.emoji == null)
              Center(child: Padding(padding: EdgeInsets.only(bottom: size * 0.14), child: GameIcon(game, size: size * 0.44))),
          ],
        ),
      ),
    );
    if (!isNew) return tile;
    // The chip is painted into the tile; this unpainted copy keeps its place
    // and its words for the web and the tests. Beside the tile's button, not
    // inside it: the button excludes its children's semantics.
    return Stack(
      children: [
        tile,
        Positioned(
          top: t.space.sm,
          right: t.space.sm,
          child: IgnorePointer(child: tid('toybox.new.${game.id}', const Opacity(opacity: 0, alwaysIncludeSemantics: true, child: _Chip(text: _TileFace.newChip, dense: true)))),
        ),
      ],
    );
  }
}

/// A launcher tile's picture: its hue under a drop shadow, its icon, its
/// title above the level dots (for grown-ups: no numbers), and "New!" on a
/// game the kid hasn't opened yet. Laid out as the widgets it replaced were.
class _TileFace extends CustomPainter {
  _TileFace({
    required this.hue,
    required this.radius,
    required this.shadow,
    required this.title,
    required this.titleStyle,
    required this.textScaler,
    required this.emoji,
    required this.icon,
    required this.levels,
    required this.level,
    required this.isNew,
    required this.chipColor,
    required this.chipStyle,
    required this.scale,
    required this.inset,
  }) : super(repaint: PaintingBinding.instance.systemFonts); // the web's fonts arrive late

  static const newChip = '✨ New!';

  final Color hue;
  final double radius;
  final BoxShadow shadow;
  final String title;
  final TextStyle titleStyle;
  final TextScaler textScaler;
  final String? emoji;
  final CustomPainter? icon;
  final int levels;
  final int level;
  final bool isNew;
  final Color chipColor;
  final TextStyle chipStyle;
  final double scale;
  final double inset;

  /// Tiles that paint the same share one image. The icon painters draw only
  /// from the game, which the title stands for.
  Object get key => ('toybox.tile', title, hue, radius, shadow, titleStyle, textScaler, emoji, levels, level, isNew, chipColor, chipStyle, scale, inset);

  /// How far the shadow reaches past the tile.
  EdgeInsets get outset {
    final reach = shadow.blurSigma * 3 + shadow.spreadRadius, d = shadow.offset;
    return EdgeInsets.fromLTRB(math.max(0, reach - d.dx), math.max(0, reach - d.dy), math.max(0, reach + d.dx), math.max(0, reach + d.dy));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final box = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius));
    // A flat fill: a gradient was the launcher's biggest fill cost before.
    canvas
      ..drawRRect(box.shift(shadow.offset).inflate(shadow.spreadRadius), shadow.toPaint())
      ..drawRRect(box, Paint()..color = hue);

    // The icon: a square 0.44 of the tile, centered above the title.
    final side = size.width * 0.44;
    final iconCenter = Offset(size.width / 2, size.height * 0.43);
    final painter = icon;
    if (painter != null) {
      canvas.save();
      canvas.translate(iconCenter.dx - side / 2, iconCenter.dy - side / 2);
      painter.paint(canvas, Size.square(side));
      canvas.restore();
    } else if (emoji != null) {
      _paintText(canvas, TextSpan(text: emoji, style: EmojiImages.style(side)), center: iconCenter, scaler: TextScaler.noScaling);
    }

    // The level dots along the bottom, the title above them, shrunk to fit
    // a long one ("Letter & Name Tracing") rather than lose its end.
    final dot = 7 * scale, step = dot + 4 * scale;
    final dotsMid = size.height - inset - dot / 2;
    final dotInk = inkOnColor(hue);
    for (var i = 1; i <= levels; i++) {
      final x = size.width / 2 + (i - (levels + 1) / 2) * step;
      canvas.drawCircle(Offset(x, dotsMid), dot / 2, Paint()..color = dotInk.withValues(alpha: i <= level ? 0.95 : 0.35));
    }
    final titlePainter = TextPainter(text: TextSpan(text: title, style: titleStyle), textDirection: TextDirection.ltr, maxLines: 1, textScaler: textScaler)..layout();
    final room = size.width - 2 * inset;
    final k = titlePainter.width > room ? room / titlePainter.width : 1.0;
    final titleBottom = dotsMid - dot / 2 - 4 * scale;
    canvas.save();
    canvas.translate(size.width / 2 - titlePainter.width * k / 2, titleBottom - titlePainter.height * k);
    canvas.scale(k);
    titlePainter.paint(canvas, Offset.zero);
    canvas.restore();
    titlePainter.dispose();

    if (isNew) {
      final label = TextPainter(text: TextSpan(text: newChip, style: chipStyle), textDirection: TextDirection.ltr, maxLines: 1, textScaler: textScaler)..layout();
      final pad = EdgeInsets.symmetric(horizontal: 12 * scale, vertical: 4 * scale);
      final chip = Rect.fromLTWH(size.width - inset - label.width - pad.horizontal, inset, label.width + pad.horizontal, label.height + pad.vertical);
      final pill = RRect.fromRectAndRadius(chip, Radius.circular(chip.height / 2));
      canvas
        ..drawRRect(pill.shift(shadow.offset).inflate(shadow.spreadRadius), shadow.toPaint())
        ..drawRRect(pill, Paint()..color = chipColor);
      label.paint(canvas, chip.topLeft + pad.topLeft);
      label.dispose();
    }
  }

  static void _paintText(Canvas canvas, TextSpan span, {required Offset center, required TextScaler scaler}) {
    final p = TextPainter(text: span, textDirection: TextDirection.ltr, textAlign: TextAlign.center, maxLines: 1, textScaler: scaler)..layout();
    p.paint(canvas, center - Offset(p.width / 2, p.height / 2));
    p.dispose();
  }

  @override
  bool shouldRepaint(_TileFace old) => old.key != key;
}

/// A game's picture: its emoji, or for Bubble Pop painted bubbles (the
/// bubble emoji is newer than Android 10, so the kitchen frame can't draw it),
/// for Build-a-Creature one of its creatures, and for Dot-to-Dot a star half
/// joined (a plain star reads as a reward, not a game), for Who Has More?
/// one of its buses, for Letter Monster its monster and a biscuit, and for
/// Word Pop a bubble that says "go".
class GameIcon extends StatelessWidget {
  const GameIcon(this.game, {super.key, required this.size});
  final GameInfo game;
  final double size;

  static const _creature = Creature({CreaturePart.body: 0, CreaturePart.face: 0, CreaturePart.top: 2, CreaturePart.legs: 1, CreaturePart.arms: 1}, 2);

  /// The painter of a picture that isn't the game's emoji; null for an emoji.
  static CustomPainter? painterFor(GameInfo game, DTheme t) => switch (game.id) {
        'bubbles' => const _BubblesIcon(),
        'creature' => CreaturePainter(_creature),
        'dots' => _DotsIcon(t.text.kidTitle),
        'beads' => const _BeadsIcon(),
        'compare' => const CompareIcon(),
        'lettermonster' => const LetterMonsterIcon(),
        'wordpop' => const WordPopIcon(),
        _ => null,
      };

  @override
  Widget build(BuildContext context) => switch (painterFor(game, DTheme.of(context))) {
        final painter? => SizedBox.square(dimension: size, child: RepaintBoundary(child: DStillPaint(painter: painter))),
        null => DEmoji(game.emoji, size: size),
      };
}

/// A mini counting rack: two rods, five red beads and five white on each.
class _BeadsIcon extends CustomPainter {
  const _BeadsIcon();

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final d = s / 7.4;
    const wood = Color(0xFFB7814C);
    final frame = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(s * 0.12));
    canvas
      ..drawRRect(frame, Paint()..color = wood)
      ..drawRRect(frame, Paint()
        ..color = Color.lerp(wood, const Color(0xFF2B2440), 0.45)!
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.03);
    for (var row = 0; row < 2; row++) {
      final y = size.height * (row == 0 ? 0.3 : 0.7);
      canvas.drawLine(Offset(2 * d, y), Offset(size.width - 2 * d, y), Paint()
        ..color = const Color(0xFF9AA0A8)
        ..strokeWidth = d * 0.16
        ..strokeCap = StrokeCap.round);
      for (var i = 0; i < 10; i++) {
        final x = i < 5 ? 2 * d + i * d * 1.02 : size.width - 2 * d - (9 - i) * d * 1.02 - d * 0.5;
        final r = d * 0.46;
        final red = i < 5;
        canvas.drawCircle(Offset(x, y), r, Paint()..color = red ? const Color(0xFFE5484D) : const Color(0xFFF7F7F7));
        if (!red) {
          canvas.drawCircle(Offset(x, y), r, Paint()
            ..color = const Color(0xFFB9BEC7)
            ..style = PaintingStyle.stroke
            ..strokeWidth = s * 0.012);
        }
        canvas.drawCircle(Offset(x - r * 0.3, y - r * 0.3), r * 0.16, Paint()..color = (red ? Colors.white : const Color(0xFFD9DDE3)).withValues(alpha: 0.9));
      }
    }
  }

  @override
  bool shouldRepaint(_BeadsIcon old) => false;
}

class _BubblesIcon extends CustomPainter {
  const _BubblesIcon();

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    const bubbles = [(0.42, 0.58, 0.3, Color(0xFFA066E8)), (0.76, 0.3, 0.19, Color(0xFFF06BA8)), (0.8, 0.76, 0.12, Color(0xFFF7C531)), (0.2, 0.2, 0.1, Color(0xFF4CC46A))];
    final rim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.022
      ..color = Colors.white.withValues(alpha: 0.95);
    final shine = Paint()..color = Colors.white.withValues(alpha: 0.9);
    for (final (x, y, r, color) in bubbles) {
      final c = Offset(x * s, y * s), radius = r * s;
      final fill = Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.35, -0.35),
          colors: [Colors.white.withValues(alpha: 0.9), color.withValues(alpha: 0.7), color],
          stops: const [0, 0.55, 1],
        ).createShader(Rect.fromCircle(center: c, radius: radius));
      canvas
        ..drawCircle(c, radius, fill)
        ..drawCircle(c, radius, rim)
        ..drawOval(Rect.fromCenter(center: c + Offset(-radius * 0.38, -radius * 0.42), width: radius * 0.42, height: radius * 0.26), shine);
    }
  }

  @override
  bool shouldRepaint(_BubblesIcon old) => false;
}

/// Dot-to-Dot's tile: the star's five numbered dots, joined from 1 to 3
/// along its outline.
class _DotsIcon extends CustomPainter {
  const _DotsIcon(this.font);
  final TextStyle font;

  @override
  void paint(Canvas canvas, Size size) {
    final g = DotGeometry.of(dotArtOf('star'), 5);
    canvas.save();
    canvas.scale(size.shortestSide / 1000);
    Paint line(double alpha, double width) => Paint()
      ..color = Colors.white.withValues(alpha: alpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(g.between(g.dots[2], g.length), line(0.35, 18));
    canvas.drawPath(g.between(0, g.dots[2]), line(1, 58));
    for (var i = 0; i < g.points.length; i++) {
      canvas.drawCircle(g.points[i], 92, Paint()..color = Colors.white);
      final label = TextPainter(
        text: TextSpan(text: '${i + 1}', style: font.copyWith(fontSize: 110, height: 1, fontWeight: FontWeight.w700, color: const Color(0xFF2B2440))),
        textDirection: TextDirection.ltr,
      )..layout();
      label.paint(canvas, g.points[i] - Offset(label.width / 2, label.height / 2));
      label.dispose();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_DotsIcon old) => old.font != font;
}

class _Chip extends StatelessWidget {
  const _Chip({required this.text, this.dense = false});
  final String text;
  final bool dense;

  static TextStyle style(DTheme t, {required bool dense}) => (dense ? t.text.label : t.text.title).copyWith(fontWeight: FontWeight.w800);

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: dense ? t.space.sm : t.space.md, vertical: dense ? t.space.xxs : t.space.xs),
      decoration: BoxDecoration(color: t.colors.surfaceRaised, borderRadius: t.radius.pill, boxShadow: t.elevation.e1),
      child: Text(text, style: style(t, dense: dense)),
    );
  }
}

/// Waits until the device settings stream reflects toddler lock off (or a
/// short deadline), so the router's redirect does not still see it on.
Future<void> _waitForToddlerLockCleared(WidgetRef ref) async {
  if (!ref.read(deviceSettingsProvider).toddlerLock) return;
  final done = Completer<void>();
  final sub = ref.listenManual<bool>(
    deviceSettingsProvider.select((s) => s.toddlerLock),
    (_, next) {
      if (!next && !done.isCompleted) done.complete();
    },
    fireImmediately: true,
  );
  try {
    await done.future.timeout(const Duration(seconds: 3), onTimeout: () {});
  } finally {
    sub.close();
  }
}

/// Settings live behind a 3-second hold, then the PIN (SPEC §9.3).
class _GrownUpCorner extends ConsumerWidget {
  const _GrownUpCorner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    // The only exit from toddler lock must meet the touch target regardless
    // of uiScale: at least 48 dp on phones, 64 dp on walls (SPEC §11.1, §9.3).
    final target = math.max(t.isWall ? 64.0 : 48.0, t.space.touch);
    return DHoldToActivate(
      id: 'toybox.grownups',
      semanticLabel: 'Grown-ups: hold for the Toybox settings',
      onActivated: () => unawaited(() async {
        if (!await ensureGrownUp(context, ref, reason: 'The Toybox settings are for grown-ups')) return;
        if (!context.mounted) return;
        final s = ref.read(deviceSettingsProvider);
        if (s.toddlerLock) {
          // The one way out of toddler lock (SPEC §9.3).
          final session = ref.read(sessionProvider);
          try {
            await updateDeviceSettings(ref.read(writerProvider), deviceId: session.effectiveDeviceId, current: s, patch: {'toddlerLock': false});
          } on StateError {
            if (context.mounted) {
              ref.read(toastProvider).show('Only a Hub admin display can change that setting', emoji: '🔒', tone: DBannerTone.warning);
            }
            return;
          }
          if (!context.mounted) return;
          ref.read(toastProvider).show('Toddler lock off', emoji: '🔓');
          // The synced row write lands before the Drift stream emits the new
          // value to deviceSettingsProvider; the router redirect still reads
          // the old toddlerLock notifier until that update arrives, so wait
          // for it (SPEC §9.3) rather than bouncing / back to /toybox.
          await _waitForToddlerLockCleared(ref);
          if (!context.mounted) return;
          ref.read(routerProvider).go('/');
          return;
        }
        ref.read(routerProvider).go('/settings/toybox');
      }()),
      child: SizedBox.square(
        dimension: target,
        child: Center(
          child: Container(
            width: 48 * t.scale,
            height: 48 * t.scale,
            decoration: BoxDecoration(color: t.colors.surfaceSunken, shape: BoxShape.circle),
            alignment: Alignment.center,
            child: Icon(Icons.settings_rounded, size: 24 * t.scale, color: t.colors.inkTertiary),
          ),
        ),
      ),
    );
  }
}

/// Out of time today, or outside the Toybox's hours.
class _Sleeping extends ConsumerWidget {
  const _Sleeping({required this.why});
  final String? why;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(toyboxSettingsProvider);
    final opens = why == 'hours' && s.opens != null ? 'It wakes up at ${s.opens}.' : 'Back tomorrow!';
    return Center(child: DEmptyState(id: 'toybox.sleeping', emoji: '😴', title: 'The Toybox is sleeping', message: opens));
  }
}
