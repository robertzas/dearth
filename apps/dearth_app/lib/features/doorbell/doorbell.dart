import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/display_state.dart';
import '../../core/data/household.dart';
import '../../core/providers.dart';
import '../../core/sound.dart';

/// A doorbell ring from Home Assistant, through the Hub (SPEC FR-HA-03).
@immutable
class DoorbellRing {
  const DoorbellRing({required this.id, required this.name, this.camera});

  /// Null when [j] isn't a ring (no id).
  static DoorbellRing? fromJson(Map<String, Object?> j) {
    final id = j['id'];
    if (id is! String || id.isEmpty) return null;
    final name = (j['name'] as String?)?.trim() ?? '';
    final camera = (j['camera'] as String?)?.trim() ?? '';
    return DoorbellRing(id: id, name: name.isEmpty ? kSomeoneAtTheDoor : name, camera: camera.isEmpty ? null : camera);
  }

  final String id;
  final String name;

  /// The camera entity to show, if any.
  final String? camera;

  @override
  bool operator ==(Object other) => other is DoorbellRing && other.id == id && other.name == name && other.camera == camera;

  @override
  int get hashCode => Object.hash(id, name, camera);
}

const String kSomeoneAtTheDoor = 'Someone’s at the door';

/// The ring on screen, if any. A ring wakes the display (from the photo
/// frame, Night or a dark screen), chimes once, and shows the camera until
/// someone taps Dismiss here or on another display, or [showFor] passes.
/// Kid-room displays never get one: the Hub leaves them out.
class DoorbellController extends Notifier<DoorbellRing?> {
  static const showFor = Duration(minutes: 2);
  Timer? _close;

  /// A ring that arrived in Privacy is held, not chimed or shown, until the
  /// grown-up leaves Privacy (FR-DSP-01).
  bool _pending = false;

  @override
  DoorbellRing? build() {
    final client = ref.watch(syncClientProvider);
    final sub = client?.ephemeral.where((m) => m.channel == kDoorbellChannel).listen((m) => receive(m.data));
    ref.listen(displayProvider.select((d) => d.privacy || d.mode == DisplayMode.privacy), (_, private) {
      if (!private) _surface();
    });
    ref.listen(deviceSettingsProvider.select((s) => s.toddlerLock), (_, locked) {
      if (!locked) _surface();
    });
    ref.onDispose(() {
      unawaited(sub?.cancel());
      _close?.cancel();
    });
    return null;
  }

  /// Privacy and Toddler lock are kid surfaces: a ring there is held without
  /// waking the display or chiming, and shown once both are off (FR-DSP-01,
  /// SPEC §9.3).
  bool get _private {
    final d = ref.read(displayProvider);
    return d.privacy || d.mode == DisplayMode.privacy || ref.read(deviceSettingsProvider).toddlerLock;
  }

  /// A message on the doorbell channel: a ring, or its dismissal.
  void receive(Map<String, Object?> data) {
    if (data['dismissed'] == true) {
      if (state != null && state!.id == data['id']) _clear();
      return;
    }
    final ring = DoorbellRing.fromJson(data);
    if (ring == null) return;
    final fresh = state?.id != ring.id;
    state = ring;
    if (_private) {
      _pending = true;
      _close?.cancel();
      _close = null;
      return;
    }
    _pending = false;
    _close?.cancel();
    _close = Timer(showFor, _clear);
    if (!fresh) return;
    ref.read(displayProvider.notifier).wake();
    unawaited(ref.read(effectiveSoundProvider).play(Sfx.doorbell));
  }

  /// Shows and chimes a ring held back by Privacy once the PIN exits it.
  void _surface() {
    if (!_pending || _private || state == null) return;
    _pending = false;
    _close?.cancel();
    _close = Timer(showFor, _clear);
    ref.read(displayProvider.notifier).wake();
    unawaited(ref.read(effectiveSoundProvider).play(Sfx.doorbell));
  }

  /// Closes the popup here and, through the Hub, on every display.
  void dismiss() {
    final ring = state;
    if (ring == null) return;
    _clear();
    final api = ref.read(hubApiProvider);
    if (api != null) unawaited(api.dismissDoorbell(ring.id).catchError((Object _) {}));
  }

  void _clear() {
    _pending = false;
    _close?.cancel();
    _close = null;
    state = null;
  }
}

final doorbellProvider = NotifierProvider<DoorbellController, DoorbellRing?>(DoorbellController.new);

/// Fetches one frame of a camera, [width] pixels wide; null without a Hub.
/// Tests replace it.
typedef CameraFrameFetch = Future<Uint8List> Function(String camera, int width);

final cameraFrameFetchProvider = Provider<CameraFrameFetch?>((ref) {
  final api = ref.watch(hubApiProvider);
  if (api == null) return null;
  return (camera, width) => api.cameraFrame(camera, width: width);
});

/// The doorbell popup over everything but the clock check: a flat scrim
/// (no blur, SPEC §12), the door's name, the camera and Dismiss. Always
/// mounted in AppFrame.
class DoorbellLayer extends ConsumerWidget {
  const DoorbellLayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ring = ref.watch(doorbellProvider);
    // Privacy mode and Toddler lock (FR-DSP-01, SPEC §9.3): the camera and
    // visitor’s name stay hidden until a grown-up leaves them with their PIN.
    final private = ref.watch(displayProvider.select((d) => d.privacy || d.mode == DisplayMode.privacy)) ||
        ref.watch(deviceSettingsProvider.select((s) => s.toddlerLock));
    if (ring == null || private) return const SizedBox.shrink();
    final t = DTheme.of(context);
    // Above the Navigator: needs its own Material (text style). The scrim
    // takes the taps meant for the app beneath.
    return BlockSemantics(
      child: Semantics(
        container: true,
        scopesRoute: true,
        namesRoute: true,
        explicitChildNodes: true,
        label: 'Doorbell: ${ring.name}',
        child: Material(
          type: MaterialType.transparency,
          child: ColoredBox(
            color: const Color(0xB3000000),
            child: SafeArea(
              child: Center(
                child: Padding(
                  padding: EdgeInsets.all(t.space.lg),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: 1040 * t.scale),
                    child: _DoorbellCard(key: ValueKey(ring.id), ring: ring),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DoorbellCard extends ConsumerWidget {
  const _DoorbellCard({super.key, required this.ring});
  final DoorbellRing ring;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final c = t.colors;
    final camera = ring.camera;
    final card = Container(
      padding: EdgeInsets.all(t.space.lg),
      decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: t.radius.card, boxShadow: t.elevation.e2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              DEmoji('🔔', size: 48 * t.scale),
              SizedBox(width: t.space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    tid('doorbell.title', Text(ring.name, style: t.text.h2, maxLines: 1, overflow: TextOverflow.ellipsis)),
                    if (ring.name != kSomeoneAtTheDoor) Text(kSomeoneAtTheDoor, style: t.text.body.copyWith(color: c.inkSecondary), maxLines: 1),
                  ],
                ),
              ),
            ],
          ),
          if (camera != null) ...[
            SizedBox(height: t.space.md),
            Flexible(
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: ClipRRect(borderRadius: t.radius.card, child: DoorbellCamera(key: ValueKey(camera), camera: camera)),
              ),
            ),
          ],
          SizedBox(height: t.space.lg),
          DButton(label: 'Dismiss', id: 'doorbell.dismiss', size: DButtonSize.lg, expand: true, onPressed: () => ref.read(doorbellProvider.notifier).dismiss()),
        ],
      ),
    );
    if (reducedMotionOf(context)) return tid('doorbell.popup', card);
    return tid(
      'doorbell.popup',
      TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: t.motion(DMotion.standard),
        curve: DMotion.emphasizedCurve,
        builder: (context, v, child) => FractionalTranslation(translation: Offset(0, (1 - v) * 0.08), child: child),
        child: card,
      ),
    );
  }
}

/// A doorbell camera, refreshed from snapshots: 2 frames a second on T1,
/// 4 elsewhere (SPEC FR-HA-03). Each frame is asked for at the box's pixel
/// width (HA resizes it) and decoded at that size off the UI thread; the
/// next is asked for only once the last has landed, so a slow camera never
/// piles up requests. The last good frame stays up while the next loads.
class DoorbellCamera extends ConsumerStatefulWidget {
  const DoorbellCamera({super.key, required this.camera});
  final String camera;

  @override
  ConsumerState<DoorbellCamera> createState() => _DoorbellCameraState();
}

class _DoorbellCameraState extends ConsumerState<DoorbellCamera> {
  ui.Image? _frame;
  bool _failed = false;
  int _width = 0;
  Timer? _next;
  bool _started = false;
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _next?.cancel();
    _frame?.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    final fetch = ref.read(cameraFrameFetchProvider);
    final every = ref.read(perfTierProvider) == PerfTier.t1 ? const Duration(milliseconds: 500) : const Duration(milliseconds: 250);
    final took = Stopwatch()..start();
    var wait = every;
    try {
      if (fetch == null) throw StateError('No Hub');
      final bytes = await fetch(widget.camera, _width);
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: _width);
      final image = (await codec.getNextFrame()).image;
      codec.dispose();
      if (_disposed) {
        image.dispose();
        return;
      }
      final old = _frame;
      // RawImage draws its own clone, so the old one can go at once.
      setState(() {
        _frame = image;
        _failed = false;
      });
      old?.dispose();
    } on Object {
      if (_disposed) return;
      if (!_failed) setState(() => _failed = true);
      wait = const Duration(seconds: 2);
    }
    if (_disposed) return;
    final left = wait - took.elapsed;
    _next = Timer(left.isNegative ? Duration.zero : left, () => unawaited(_fetch()));
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(builder: (context, box) {
      final px = (box.maxWidth.isFinite ? box.maxWidth * dpr : 960).round().clamp(160, 1920);
      // Resizes past a few pixels only: a frame asked for at every layout
      // wobble would never hit the Hub's shared frame.
      if (_width == 0 || (px - _width).abs() > 64) _width = math.max(px, 160);
      if (!_started) {
        _started = true;
        scheduleMicrotask(() {
          if (!_disposed) unawaited(_fetch());
        });
      }
      final frame = _frame;
      return tid(
        'doorbell.camera',
        RepaintBoundary(
          child: frame != null
              ? Semantics(
                  image: true,
                  label: 'Doorbell camera',
                  child: ExcludeSemantics(child: RawImage(image: frame, fit: BoxFit.cover, width: box.maxWidth, height: box.maxHeight)),
                )
              : ColoredBox(
                  color: t.colors.surfaceSunken,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        DEmoji(_failed ? '📷' : '⏳', size: 40 * t.scale),
                        SizedBox(height: t.space.sm),
                        Text(_failed ? 'The camera isn’t answering' : 'Connecting to the camera…', style: t.text.body.copyWith(color: t.colors.inkSecondary)),
                      ],
                    ),
                  ),
                ),
        ),
      );
    });
  }
}
