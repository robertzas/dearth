import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/display_state.dart';
import '../../app/grown_up.dart';
import '../../core/data/calendar.dart';
import '../../core/data/household.dart';
import '../../core/format.dart';
import '../../core/pictures/hub_pictures.dart';
import '../../core/providers.dart';
import '../calendar/event_visuals.dart';
import '../timers/timers.dart';
import 'art_pack.dart';
import 'photos_data.dart';

/// The photo frame (SPEC §10.4 FR-SSV): crossfades (ambient 1.2 s), pairs
/// portraits on landscape screens, uses Hub pre-blurred backgrounds (no
/// runtime blur), precaches the next slide, keeps the photos coming up on
/// this display's disk, and falls back to those and then to the art pack.
/// A tap only wakes; a long press opens photo options (grown-up).
class Screensaver extends StatelessWidget {
  const Screensaver({super.key, this.privacy = false});

  /// Privacy mode (FR-DSP-01): photos and clock only; a long press asks for
  /// the grown-up PIN to leave.
  final bool privacy;

  // Its own Navigator: the display layer sits above the app's Navigator, and
  // the app is offstage meanwhile, so the photo options (FR-PHO-09) and the
  // PIN sheet before them open here, over the photo. The scope keeps it off
  // the root Navigator's HeroController.
  @override
  Widget build(BuildContext context) => tid(
        'screensaver',
        HeroControllerScope.none(
          child: Navigator(onGenerateRoute: (_) => PageRouteBuilder<void>(pageBuilder: (_, _, _) => _PhotoFrame(privacy: privacy))),
        ),
      );
}

/// How many of the photos coming up each display keeps (FR-SSV-06).
const kPhotosAhead = 200;

/// The pictures [s] shows on a screen of [size]: its photos in order, and the
/// blurred copy behind one that doesn't fill it. The slide, its precache and
/// the photos kept ahead all ask here, so they share one file and one decoded
/// image.
({List<HubPicture?> photos, HubPicture? backdrop}) slidePictures(Slide s, Size size, double dpr) {
  final w = (size.width / math.max(1, s.photos.length) * dpr).round();
  final h = (size.height * dpr).round();
  final pair = s.photos.length > 1;
  final first = s.photos.firstOrNull;
  // Without a known shape (the Hub built into the app can't measure one) a
  // photo fills the screen.
  final fills = pair || first?.width == null || isPortrait(first!) == (size.width < size.height);
  final shas = [for (final p in s.photos) blobSha(p.blobRef)];
  return (
    photos: [for (final sha in shas) sha == null ? null : HubPicture.blob(sha, width: w, height: h, crop: pair, fill: fills)],
    backdrop: fills || shas.first == null ? null : HubPicture.backdrop(shas.first!),
  );
}

class _PhotoFrame extends ConsumerStatefulWidget {
  const _PhotoFrame({this.privacy = false});
  final bool privacy;

  @override
  ConsumerState<_PhotoFrame> createState() => _PhotoFrameState();
}

class _PhotoFrameState extends ConsumerState<_PhotoFrame> with SingleTickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(vsync: this, duration: DMotion.ambient, value: 1);
  late final CurvedAnimation _fadeIn = CurvedAnimation(parent: _fade, curve: Curves.easeInOut);
  Slide? _current;
  Slide? _previous;

  /// Null while its photos are being fetched.
  Slide? _upcoming;
  Timer? _timer;
  Timer? _precache;
  Timer? _loading;
  Timer? _stock;

  /// The first slide's photos are being fetched.
  bool _starting = false;

  /// The slide's time is up and the next one isn't ready: it shows as soon
  /// as it is.
  bool _late = false;

  /// Counts the slides asked for, so an answer that took too long is dropped.
  int _asked = 0;

  /// A photo coming up is being kept, and those that couldn't be, not asked
  /// for again while this frame shows.
  bool _stocking = false;
  final Set<HubPicture> _notKept = {};

  bool get _landscape {
    final s = MediaQuery.sizeOf(context);
    return s.width >= s.height;
  }

  @override
  void initState() {
    super.initState();
    // Listen while the frame shows: the app below is offstage under a
    // disabled TickerMode, so Riverpod has paused its subscriptions, and a
    // plain read could see an empty or stale pool. If the art fallback
    // started before the photos loaded, switch over once they arrive.
    ref.listenManual(screensaverPoolProvider, (_, pool) {
      if (pool == null || !mounted || _starting) return;
      final onArt = _current?.art != null && pool.isNotEmpty;
      if ((_current == null || onArt) && !_starting) setState(() => _start(fadeIn: true));
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_current != null || _loading != null || _starting) return;
    if (ref.read(screensaverPoolProvider) != null) {
      _start();
    } else {
      // The clock overlay shows meanwhile; if the database is slow (a busy
      // web worker), the art pack starts rather than a black frame (FR-SSV-06).
      _loading = Timer(const Duration(seconds: 2), () {
        if (mounted && _current == null && !_starting) setState(() => _start(fadeIn: true));
      });
    }
  }

  void _start({bool fadeIn = false}) {
    _loading?.cancel();
    final first = _deal();
    if (!_keeps(first)) return _begin(first, fadeIn: fadeIn);
    // The clock overlay shows meanwhile, so not for long.
    _starting = true;
    unawaited(_orKept(first, patience: const Duration(seconds: 3)).then((s) {
      if (mounted) setState(() => _begin(s, fadeIn: true));
    }));
  }

  void _begin(Slide first, {required bool fadeIn}) {
    _starting = false;
    _current = first;
    if (fadeIn) {
      final reduced = DTheme.of(context).reducedMotion || MediaQuery.disableAnimationsOf(context);
      if (reduced) {
        _fade.value = 1;
      } else {
        _fade.forward(from: 0);
      }
    }
    _schedule();
    _readyNext();
  }

  List<PhotoItem> get _pool => ref.read(screensaverPoolProvider) ?? const [];

  Slide _deal() => ref.read(slideDecksProvider).all.next(_pool, landscape: _landscape, artCount: kArtCount);

  /// Whether [s] has photos that this display keeps on its disk.
  bool _keeps(Slide s) => s.photos.isNotEmpty && (ref.read(hubPicturesProvider)?.keeps ?? false);

  /// [s] once its photos are on the disk. With the Hub away and a photo
  /// missing, a slide of the photos that are there instead, and [s] waits for
  /// the Hub; with none there, [s] shows as art (FR-SSV-06).
  Future<Slide> _orKept(Slide s, {Duration patience = const Duration(seconds: 20)}) async {
    final pictures = ref.read(hubPicturesProvider);
    if (pictures == null) return s;
    final size = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final (:photos, :backdrop) = slidePictures(s, size, dpr);
    var away = false;
    for (final p in photos.nonNulls) {
      if (!away) away = await pictures.keep(p).timeout(patience, onTimeout: () => Kept.away) == Kept.away;
    }
    if (!away && backdrop != null) await pictures.keep(backdrop).timeout(patience, onTimeout: () => Kept.away);
    if (!away || !mounted) return s;
    final kept = pictures.keptPhotos(edge: (size.longestSide * dpr).round());
    final here = [for (final p in _pool) if (kept.contains(blobSha(p.blobRef))) p];
    if (here.isEmpty) return s;
    final decks = ref.read(slideDecksProvider);
    decks.all.putBack(s);
    return decks.kept.next(here, landscape: _landscape, artCount: kArtCount);
  }

  void _readyNext() {
    final ask = ++_asked;
    _late = false;
    final next = _deal();
    if (!_keeps(next)) {
      _upcoming = next;
      return;
    }
    _upcoming = null;
    unawaited(_orKept(next).then((s) {
      if (!mounted || ask != _asked) return;
      _upcoming = s;
      if (_late) {
        _advance();
      } else {
        _stockUp();
      }
    }));
  }

  /// Fetches the photos coming up onto the disk (FR-SSV-06), one at a time
  /// with a pause after each: the Hub cuts every size when it is first asked
  /// for, and the frame has other things to do. Stops at a failure; the next
  /// slide starts it again.
  void _stockUp() {
    if (_stocking) return;
    _stocking = true;
    _stock = Timer(const Duration(seconds: 2), () async {
      final pictures = ref.read(hubPicturesProvider);
      final size = MediaQuery.sizeOf(context);
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final ahead = ref.read(slideDecksProvider).all.ahead(_pool, landscape: _landscape, photos: kPhotosAhead);
      final next = [
        for (final s in ahead)
          if (slidePictures(s, size, dpr) case (:final photos, :final backdrop)) ...[...photos, backdrop],
      ].nonNulls.where((p) => !(pictures?.has(p) ?? true) && !_notKept.contains(p)).firstOrNull;
      final got = next == null ? null : await pictures!.keep(next);
      if (got == Kept.missing || got == Kept.unsaved) _notKept.add(next!);
      _stocking = false;
      if (mounted && (got == Kept.yes || got == Kept.missing)) _stockUp();
    });
  }

  int get _seconds => (ref.read(settingMapProvider(SettingKeys.screensaver))['photoSeconds'] as num?)?.toInt().clamp(10, 120) ?? 30;

  void _schedule() {
    _timer?.cancel();
    _precache?.cancel();
    final period = Duration(seconds: _seconds);
    _precache = Timer(period - const Duration(seconds: 5), () {
      if (mounted && _upcoming != null) _precacheSlide(_upcoming!);
    });
    _timer = Timer(period, _advance);
  }

  void _advance() {
    if (!mounted) return;
    final next = _upcoming;
    _late = next == null;
    if (next == null) return;
    final reduced = DTheme.of(context).reducedMotion || MediaQuery.disableAnimationsOf(context);
    setState(() {
      _previous = reduced ? null : _current;
      _current = next;
    });
    if (reduced) {
      _fade.value = 1;
    } else {
      _fade.forward(from: 0).whenComplete(() {
        if (mounted) setState(() => _previous = null);
      });
    }
    _schedule();
    _readyNext();
  }

  void _precacheSlide(Slide s) {
    final pictures = ref.read(hubPicturesProvider);
    if (pictures == null || s.photos.isEmpty) return;
    final (:photos, :backdrop) = slidePictures(s, MediaQuery.sizeOf(context), MediaQuery.devicePixelRatioOf(context));
    for (final p in [...photos, backdrop].nonNulls) {
      // The slide shows art for one that fails.
      unawaited(precacheImage(pictures.image(p), context, onError: (_, _) {}));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _precache?.cancel();
    _loading?.cancel();
    _stock?.cancel();
    _fadeIn.dispose();
    _fade.dispose();
    super.dispose();
  }

  Future<void> _exitPrivacy() async {
    if (!await ensureGrownUp(context, ref, reason: 'Exit privacy mode')) return;
    if (!mounted) return;
    ref.read(displayProvider.notifier).exitPrivacy();
  }

  Future<void> _options() async {
    final slide = _current;
    if (slide == null || slide.photos.isEmpty) return;
    // Hold this photo while the grown-up decides.
    _timer?.cancel();
    _precache?.cancel();
    try {
      if (!await ensureGrownUp(context, ref, reason: 'Photo options')) return;
      if (!mounted) return;
      await _photoSheet(slide.photos.first);
    } finally {
      if (mounted && identical(_current, slide)) _schedule();
    }
  }

  Future<void> _photoSheet(PhotoItem p) {
    final w = ref.read(writerProvider);
    final source = ref.read(photoSourcesProvider).value?.where((s) => s.id == p.sourceId).firstOrNull;
    final about = [?_caption(ref, p), if (source != null) 'From ${source.name}'];
    return showDSheet<void>(
      context,
      title: 'This photo',
      id: 'ss.options',
      builder: (sheet) {
        final t = DTheme.of(sheet);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (about.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(bottom: t.space.md),
                child: tid('ss.about', Text(about.join('\n'), style: t.text.body.copyWith(color: t.colors.inkSecondary))),
              ),
            DListRow(
              id: 'ss.favorite',
              title: p.favorite ? 'Remove from favorites' : 'Favorite',
              leading: const DEmoji('⭐', size: 30),
              onTap: () async {
                if (!await ensureGrownUp(sheet, ref, reason: 'Changing favorites needs a grown-up')) return;
                if (!mounted || !sheet.mounted) return;
                await w.upsert('photo_items', p.id, {'favorite': !p.favorite});
                if (sheet.mounted) Navigator.of(sheet).pop();
              },
            ),
            DListRow(
              id: 'ss.hide',
              title: 'Hide everywhere',
              subtitle: 'It won’t show on any display',
              leading: const DEmoji('🙈', size: 30),
              onTap: () async {
                if (!await ensureGrownUp(sheet, ref, reason: 'Hiding photos needs a grown-up')) return;
                if (!mounted || !sheet.mounted) return;
                await w.upsert('photo_items', p.id, {'hidden': true});
                if (sheet.mounted) Navigator.of(sheet).pop();
                _advance();
              },
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final ss = ref.watch(settingMapProvider(SettingKeys.screensaver));
    final reduced = DTheme.of(context).reducedMotion || MediaQuery.disableAnimationsOf(context);
    final kenBurns = !reduced && (ss['kenBurns'] as bool? ?? false) && ref.watch(perfTierProvider) != PerfTier.t1;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.privacy ? null : () => ref.read(displayProvider.notifier).wake(),
      onLongPress: widget.privacy ? _exitPrivacy : _options,
      child: ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_previous != null) _SlideView(slide: _previous!, kenBurns: false, key: ValueKey('p-${_previous!.key}')),
            if (_current != null) _SlideView(slide: _current!, kenBurns: kenBurns, seconds: _seconds, opacity: reduced ? null : _fadeIn, key: ValueKey('c-${_current!.key}')),
            _Overlays(slide: _current, settings: ss, privacy: widget.privacy),
          ],
        ),
      ),
    );
  }
}

String? _caption(WidgetRef ref, PhotoItem p) {
  final parts = <String>[];
  if (p.takenMs != null) {
    final time = ref.read(householdTimeProvider);
    final taken = time.dateOfMs(p.takenMs!);
    final today = time.today();
    final years = today.year - taken.year;
    if (taken.month == today.month && taken.day == today.day && years > 0) {
      parts.add('$years ${years == 1 ? 'year' : 'years'} ago today');
    } else {
      parts.add(DateFormat('MMMM y').format(taken.utcMidnight));
    }
  }
  if (p.location != null) parts.add(p.location!);
  if (p.caption != null && p.caption!.isNotEmpty) parts.add(p.caption!);
  return parts.isEmpty ? null : parts.join(' · ');
}

class _SlideView extends ConsumerStatefulWidget {
  const _SlideView({super.key, required this.slide, required this.kenBurns, this.seconds = 30, this.opacity});
  final Slide slide;
  final bool kenBurns;
  final int seconds;

  /// Fades the slide in. Photos take it in their own paint (an image drawn
  /// with alpha); an opacity layer over a full-screen slide would be an
  /// offscreen pass the size of the screen every frame of the crossfade,
  /// and over the blurred backdrop it can't be folded into the draw.
  final Animation<double>? opacity;

  @override
  ConsumerState<_SlideView> createState() => _SlideViewState();
}

class _SlideViewState extends ConsumerState<_SlideView> with SingleTickerProviderStateMixin {
  AnimationController? _kb;

  @override
  void initState() {
    super.initState();
    _syncKenBurns();
  }

  @override
  void didUpdateWidget(_SlideView old) {
    super.didUpdateWidget(old);
    if (old.kenBurns != widget.kenBurns || (widget.kenBurns && old.seconds != widget.seconds)) _syncKenBurns();
  }

  /// Creates, starts or drops the Ken Burns controller with the setting (or
  /// reduced-motion/tier change) while the same keyed slide stays mounted.
  void _syncKenBurns() {
    if (widget.kenBurns) {
      final kb = _kb;
      if (kb == null) {
        _kb = AnimationController(vsync: this, duration: Duration(seconds: widget.seconds + 2))..forward();
      } else {
        kb.duration = Duration(seconds: widget.seconds + 2);
      }
    } else if (_kb != null) {
      _kb!.dispose();
      _kb = null;
    }
  }

  @override
  void dispose() {
    _kb?.dispose();
    super.dispose();
  }

  /// Art is drawn from an image, so it fades the way a photo does.
  Widget _art(int index) => ArtScene(index, opacity: widget.opacity);

  @override
  Widget build(BuildContext context) {
    final s = widget.slide;
    if (s.art != null) return _art(s.art!);
    final pictures = ref.watch(hubPicturesProvider);
    if (pictures == null) return _art(s.photos.first.id.hashCode.abs() % kArtCount);
    final (:photos, :backdrop) = slidePictures(s, MediaQuery.sizeOf(context), MediaQuery.devicePixelRatioOf(context));
    Widget image(int i) {
      final photo = photos[i];
      if (photo == null) return const SizedBox.shrink();
      return Image(
        image: pictures.image(photo),
        fit: photo.fill ? BoxFit.cover : BoxFit.contain,
        width: double.infinity,
        height: double.infinity,
        gaplessPlayback: true,
        opacity: widget.opacity,
        errorBuilder: (_, _, _) => _art(s.photos[i].id.hashCode.abs() % kArtCount),
      );
    }

    Widget content;
    if (s.photos.length == 2) {
      content = Row(
        children: [
          Expanded(child: image(0)),
          const SizedBox(width: 6),
          Expanded(child: image(1)),
        ],
      );
    } else if (backdrop == null) {
      content = image(0);
    } else {
      // Mismatched orientation: Hub pre-blurred background + whole photo.
      content = Stack(
        fit: StackFit.expand,
        children: [
          Image(image: pictures.image(backdrop), fit: BoxFit.cover, gaplessPlayback: true, opacity: widget.opacity, errorBuilder: (_, _, _) => const ColoredBox(color: Colors.black)),
          image(0),
        ],
      );
    }
    if (!widget.kenBurns) return content;
    final dir = s.key.hashCode.isEven ? 1.0 : -1.0;
    final kb = _kb;
    if (kb == null) return content;
    return AnimatedBuilder(
      animation: kb,
      builder: (context, child) => Transform.scale(
        scale: 1.0 + 0.06 * kb.value,
        alignment: Alignment(0.3 * dir, -0.2 * dir),
        child: child,
      ),
      child: content,
    );
  }
}

class _Overlays extends ConsumerWidget {
  const _Overlays({required this.slide, required this.settings, this.privacy = false});
  final Slide? slide;
  final Map<String, Object?> settings;
  final bool privacy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    bool on(String k) => privacy ? k == 'clock' : (settings[k] as bool? ?? true);
    final time = ref.watch(householdTimeProvider);
    final now = ref.watch(nowMinuteMsProvider);
    final h24 = ref.watch(clock24Provider);
    final imperial = ref.watch(imperialProvider);
    final wx = ref.watch(weatherProvider).value?.current;
    final next = ref.watch(upNextProvider);
    final ctx = EventContext.watch(ref);
    final wall = time.wall(now);
    final minute = now ~/ 60000;
    // Drift a few pixels every minute against uneven panel aging (FR-SSV-05).
    final drift = Offset(math.sin(minute / 7) * 10, math.cos(minute / 11) * 6) * t.scale;
    const white = Colors.white;
    // A soft glow where blurs are allowed; on T1 a crisp drop, since a
    // blurred text shadow is a blur pass per line on every frame anything
    // moves (each crossfade), the runtime blur T1 rules out (SPEC §6.2).
    final shadow = [
      if (t.elevation.blur) Shadow(color: Colors.black.withValues(alpha: 0.45), blurRadius: 12) else Shadow(color: Colors.black.withValues(alpha: 0.5), offset: Offset(0, 2 * t.scale)),
    ];
    final caption = slide == null ? null : (slide!.art != null ? kArtTitles[slide!.art!] : _caption(ref, slide!.photos.first));
    final hasRight = !privacy && ((on('nextEvent') && next != null) || (on('caption') && caption != null));

    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          const Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 360,
            child: DStillGradient(top: Color(0x00000000), bottom: Color(0x8C000000)),
          ),
          Positioned(
            left: t.space.xxl + drift.dx,
            right: t.space.xxl - drift.dx,
            bottom: t.space.xl + drift.dy,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (on('clock'))
                  // Scale the clock block down on narrow phone frames,
                  // especially Privacy mode where there is no right column
                  // and the big clock would otherwise overflow (UX-15/L2).
                  Expanded(
                    child: Align(
                      alignment: Alignment.bottomLeft,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.bottomLeft,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            tid('ss.clock', Text(formatClock(wall, h24: h24), style: t.text.clockXL.copyWith(color: white, shadows: shadow))),
                            Text(
                              [
                                DateFormat('EEEE, MMM d').format(wall),
                                if (!privacy && on('weather') && wx != null) '${conditionEmoji(wx.condition, isDay: wx.isDay)} ${formatTemp(wx.tempC, imperial: imperial)}',
                              ].join('  ·  '),
                              style: t.text.title.copyWith(color: white, shadows: shadow),
                            ),
                            if (!privacy) _TimerLine(shadow: shadow),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (on('clock') && hasRight) SizedBox(width: t.space.md),
                if (!on('clock') && hasRight) const Spacer(),
                if (hasRight)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (on('nextEvent') && next != null)
                        Text(
                          '${eventEmoji(next.occurrence.event, learned: ctx.learned)} ${next.occurrence.event.title} ${next.occurrence.startMs <= now ? 'now' : formatIn(now, next.occurrence.startMs)}',
                          style: t.text.title.copyWith(color: white, shadows: shadow),
                        ),
                      if (on('caption') && caption != null) ...[
                        SizedBox(height: t.space.xxs),
                        Text(caption, style: t.text.body.copyWith(color: white.withValues(alpha: 0.85), shadows: shadow)),
                      ],
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The next kitchen timer, so the frame stays useful while dinner cooks
/// (FR-TMR-01); it ticks on its own layer.
class _TimerLine extends ConsumerWidget {
  const _TimerLine({required this.shadow});
  final List<Shadow> shadow;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(kitchenTimersProvider).value ?? const <KitchenTimer>[];
    if (all.isEmpty) return const SizedBox.shrink();
    final now = ref.watch(countdownClockProvider).value ?? ref.read(appClockProvider).nowMs();
    final running = [for (final x in visibleTimers(all, now)) if (x.phase(now) == TimerPhase.running) x]..sort((a, b) => a.endsAtMs!.compareTo(b.endsAtMs!));
    if (running.isEmpty) return const SizedBox.shrink();
    final t = DTheme.of(context);
    final next = running.first;
    return RepaintBoundary(
      child: tid(
        'ss.timer',
        Text(
          '⏲️ ${next.label}  ${formatCountdown(next.remainingMs(now))}${running.length > 1 ? '  +${running.length - 1}' : ''}',
          style: t.text.title.copyWith(color: Colors.white, shadows: shadow, fontFeatures: const [FontFeature.tabularFigures()]),
        ),
      ),
    );
  }
}

/// Night mode: a dim, warm clock that slowly moves (SPEC FR-DSP-04).
class NightClock extends ConsumerWidget {
  const NightClock({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final settings = ref.watch(deviceSettingsProvider);
    final c = DColors.of(DThemeMode.night, highContrast: settings.highContrast, colorBlind: settings.colorBlind);
    final time = ref.watch(householdTimeProvider);
    final now = ref.watch(nowMinuteMsProvider);
    final h24 = ref.watch(clock24Provider);
    final wall = time.wall(now);
    final slot = now ~/ 600000; // moves every 10 minutes
    final align = Alignment(math.sin(slot * 1.3) * 0.5, math.cos(slot * 0.9) * 0.35);
    // FR-DSP-01: privacy mode keeps calendar details off the night clock too
    // (including when Night starts while privacy is already on); the next
    // event also follows the device's profile filter like every calendar view.
    final private = ref.watch(displayProvider.select((d) => d.privacy || d.mode == DisplayMode.privacy));
    final filter = ref.watch(calendarFilterProvider).value ?? const <String>{};
    final tomorrow = private
        ? null
        : ref
            .watch(occurrencesProvider(DayRange.single(time.today().addDays(1))))
            .value
            ?.where((o) => !o.allDay && passesFilter(o, filter))
            .firstOrNull;
    return tid(
      'nightclock',
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(displayProvider.notifier).wake(),
        child: ColoredBox(
          color: c.surface,
          child: Align(
            alignment: align,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const DEmoji('🌙', size: 56),
                Text(formatClock(wall, h24: h24), style: t.text.clockXL.copyWith(color: c.inkPrimary)),
                Text(DateFormat('EEEE, MMMM d').format(wall), style: t.text.title.copyWith(color: c.inkSecondary)),
                if (tomorrow != null) ...[
                  SizedBox(height: t.space.md),
                  Text(
                    'Tomorrow ${formatTime(time.wall(tomorrow.startMs), h24: h24)} · ${tomorrow.event.title}',
                    // Body text needs WCAG AA ink on the night surface; tertiary is too dim.
                    style: t.text.body.copyWith(color: c.inkPrimary),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
