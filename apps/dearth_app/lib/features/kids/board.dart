import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/display_state.dart';
import '../../app/grown_up.dart';
import '../../core/data/household.dart';
import '../../core/providers.dart';
import '../toybox/toybox_data.dart';
import 'celebration.dart';
import 'kid_exit.dart';
import 'kids_data.dart';
import 'kids_ops.dart';

// First–Then and choice boards (SPEC FR-KID-09/10): two or three big pictures
// a parent puts up on the spot, on the Kids screen and full screen.

/// The word over a First–Then card.
String _lead(int i) => i == 0 ? 'First' : 'Then';

/// Full screen, two or three big cards that say what they are when tapped.
Future<void> openBoard(BuildContext context, Profile kid) {
  final t = DTheme.of(context);
  return Navigator.of(context, rootNavigator: true).push<void>(PageRouteBuilder<void>(
    transitionDuration: t.motion(DMotion.standard),
    reverseTransitionDuration: t.motion(DMotion.fast),
    pageBuilder: (_, _, _) => BoardScreen(kid: kid),
    transitionsBuilder: (_, animation, _, child) => FadeTransition(opacity: animation, child: child),
  ));
}

/// The board that's up, small, at the top of her page: a tap opens it.
class BoardCard extends StatelessWidget {
  const BoardCard({super.key, required this.board, required this.kid});
  final KidBoard board;
  final Profile kid;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final then = board.kind == BoardKind.firstThen;
    final picked = board.picked;
    final label = then
        ? [for (final (i, s) in board.items.indexed) '${_lead(i)}: ${s.title}${board.isTapped(i) ? ', done' : ''}'].join('. ')
        : '${board.title} ${picked == null ? board.items.map((s) => s.title).join(' or ') : 'Picked: ${picked.title}'}';
    return DCard(
      id: 'kids.board',
      semanticLabel: label,
      padding: EdgeInsets.all(t.space.md),
      onTap: () => openBoard(context, kid),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(then ? 'First, then' : board.title, style: t.text.h2),
          SizedBox(height: t.space.sm),
          Wrap(
            spacing: t.space.md,
            runSpacing: t.space.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final (i, s) in board.items.indexed)
                _MiniItem(item: s, lead: then ? _lead(i) : null, done: board.isTapped(i), on: then ? i == board.current : board.isTapped(i)),
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniItem extends StatelessWidget {
  const _MiniItem({required this.item, required this.lead, required this.done, required this.on});
  final RoutineStep item;
  final String? lead;
  final bool done;
  final bool on;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: t.space.md, vertical: t.space.sm),
      decoration: BoxDecoration(color: on ? t.colors.accentTint : t.colors.surfaceSunken, borderRadius: t.radius.card),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          DEmoji(item.emoji ?? '⭐', size: 44 * t.scale),
          SizedBox(width: t.space.sm),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (lead != null) Text(lead!, style: t.text.caption),
                Text(item.title, style: t.text.bodyStrong, maxLines: 1, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
          if (done) ...[SizedBox(width: t.space.sm), Icon(Icons.check_circle_rounded, color: t.colors.success, size: 28 * t.scale)],
        ],
      ),
    );
  }
}

class BoardScreen extends ConsumerStatefulWidget {
  const BoardScreen({super.key, required this.kid});
  final Profile kid;

  @override
  ConsumerState<BoardScreen> createState() => _BoardScreenState();
}

class _BoardScreenState extends ConsumerState<BoardScreen> {
  late final DisplayController _display = ref.read(displayProvider.notifier);
  Timer? _voice;
  Timer? _rest;
  double _volume = 1;

  /// Set only by the grown-up exit (and the board being put away): system
  /// Back must never leave a kid surface (SPEC §11.10.6).
  bool _exiting = false;

  void _exit() {
    if (!mounted) return;
    _exiting = true;
    Navigator.of(context).pop();
  }

  // Keep-awake waits for the frame to finish, both ways (as routine_run.dart).
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _display.keepAwakeFor(const Duration(minutes: 20));
    });
    // A beat, so the pictures are up before the voice names them.
    _voice = Timer(const Duration(milliseconds: 600), _readOut);
  }

  @override
  void dispose() {
    _voice?.cancel();
    _rest?.cancel();
    final display = _display;
    Future.microtask(() => display.keepAwakeFor(Duration.zero));
    super.dispose();
  }

  /// Says [clips] one after another; a new call cuts the rest off.
  void _say(List<String> clips) {
    _voice?.cancel();
    if (clips.isEmpty || _volume <= 0) return;
    unawaited(ref.read(effectiveSoundProvider).say(clips.first, volume: _volume));
    if (clips.length > 1) {
      _voice = Timer(afterVoice(clips.first, breath: const Duration(milliseconds: 150)), () => _say(clips.sublist(1)));
    }
  }

  /// "Then! Story time!" Words a parent made up have no clip, so nothing is
  /// said for them: "Then!" alone would leave her waiting for the rest.
  List<String> _cardClips(KidBoard b, int i) {
    final clip = boardItemClip(b.items[i].title);
    if (clip == null) return const [];
    return b.kind == BoardKind.choice ? [clip] : [i == 0 ? kBoardFirstClip : kBoardThenClip, clip];
  }

  void _readOut() {
    final b = ref.read(kidBoardProvider(widget.kid.id));
    if (!mounted || b == null) return;
    _say(switch (b.kind) {
      BoardKind.firstThen when b.finished => [kBoardDoneClip],
      BoardKind.firstThen => [for (var i = b.current; i < b.items.length; i++) ..._cardClips(b, i)],
      BoardKind.choice => [?boardQuestionClip(b.title)],
    });
  }

  Future<void> _tap(KidBoard b, int i) async {
    // A second tap of a quick double lands on a card that has just changed.
    if (_rest?.isActive ?? false) return;
    final tapped = b.tap(i);
    if (tapped == null) {
      // "Then" before "first", or her pick again: it only says it.
      return b.kind == BoardKind.choice ? _say(_cardClips(b, i)) : _readOut();
    }
    _rest = Timer(const Duration(milliseconds: 900), () {});
    final forward = tapped.length > b.tapped.length;
    final finished = b.kind == BoardKind.firstThen && tapped.length == b.items.length;
    final item = b.items[i];
    final buddy = buddyEmoji(widget.kid.buddy);
    if (finished) {
      celebrate(context, emoji: item.emoji ?? '🌟', buddy: buddy, message: 'You did it!', big: true);
      _say([kBoardDoneClip]);
    } else if (b.kind == BoardKind.choice) {
      if (forward) celebrate(context, emoji: item.emoji ?? '🌟', buddy: buddy, message: 'You picked!');
      _say(_cardClips(b, i));
    } else {
      if (forward) celebrate(context, emoji: item.emoji ?? '⭐', buddy: buddy, message: randomPraise());
      _say(_cardClips(b, tapped.length));
    }
    final w = ref.read(writerProvider);
    await w.commit(tapBoardOps(
      w.op,
      kidId: widget.kid.id,
      tapped: tapped,
      total: b.kind == BoardKind.choice ? 1 : b.items.length,
      date: ref.read(todayProvider),
      nowMs: ref.read(appClockProvider).nowMs(),
    ));
  }

  Future<void> _putAway() async {
    if (ref.read(kidBoardProvider(widget.kid.id)) == null) return;
    if (!await ensureGrownUp(context, ref, reason: 'Putting a board away needs a grown-up')) return;
    if (!mounted) return;
    final w = ref.read(writerProvider);
    final toast = ref.read(toastProvider);
    final id = kidBoardId(widget.kid.id);
    // The screen closes by itself once the board is gone.
    await w.delete('routines', id);
    toast.show('Board put away', emoji: '🧺', actionLabel: 'Undo', onAction: () => w.upsert('routines', id, {'deleted': false}));
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    _volume = ref.watch(toyboxSettingsProvider.select((s) => s.volume));
    final board = ref.watch(kidBoardProvider(widget.kid.id));
    // Put away here or on another display, or midnight passed.
    ref.listen(kidBoardProvider(widget.kid.id), (was, now) {
      if (was != null && now == null && (ModalRoute.of(context)?.isCurrent ?? false)) _exit();
    });
    final choice = board?.kind == BoardKind.choice;
    return PopScope(
      canPop: _exiting,
      child: screenTid(
        'screen.board',
        Material(
          color: t.colors.surface,
          child: SafeArea(
            child: Padding(
              padding: EdgeInsets.all(t.pageMargin),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      KidExitButton(id: 'board.close', reason: 'Closing the board needs a grown-up', onExit: _exit),
                      SizedBox(width: t.space.sm),
                      Expanded(
                        child: tid(
                          'board.title',
                          Text(
                            board == null ? '' : (choice ? board.title : (board.finished ? 'All done!' : 'First, then')),
                            style: t.isPhone ? t.text.title : t.text.h1,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      DIconButton(icon: Icons.volume_up_rounded, label: 'Say it again', id: 'board.say', tone: DButtonTone.ghost, onPressed: _readOut),
                      if (ref.watch(canMakeBoardsProvider))
                        DIconButton(icon: Icons.delete_outline_rounded, label: 'Put the board away', id: 'board.clear', tone: DButtonTone.ghost, onPressed: _putAway),
                    ],
                  ),
                  SizedBox(height: t.space.md),
                  Expanded(child: board == null ? const SizedBox() : _Cards(board: board, onTap: (i) => _tap(board, i))),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The cards side by side, or stacked on a tall screen.
class _Cards extends StatelessWidget {
  const _Cards({required this.board, required this.onTap});
  final KidBoard board;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final then = board.kind == BoardKind.firstThen;
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth > box.maxHeight;
      return Flex(
        direction: wide ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, s) in board.items.indexed) ...[
            if (i > 0)
              then
                  ? Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: Icon(wide ? Icons.arrow_forward_rounded : Icons.arrow_downward_rounded, size: 56 * t.scale, color: t.colors.inkSecondary),
                    )
                  : SizedBox.square(dimension: t.gutter),
            Expanded(
              child: _BigCard(
                key: ValueKey(s.id),
                index: i,
                item: s,
                lead: then ? _lead(i) : null,
                tapped: board.isTapped(i),
                on: then ? i == board.current : board.isTapped(i),
                onTap: () => onTap(i),
              ),
            ),
          ],
        ],
      );
    });
  }
}

class _BigCard extends StatelessWidget {
  const _BigCard({super.key, required this.index, required this.item, required this.lead, required this.tapped, required this.on, required this.onTap});
  final int index;
  final RoutineStep item;
  final String? lead;
  final bool tapped;

  /// The card to look at: what's on now, or what she picked.
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final c = t.colors;
    final state = lead == null ? (tapped ? ', picked' : '') : (tapped ? ', done' : (on ? ', now' : ''));
    return DPressable(
      id: 'board.card.$index',
      semanticLabel: '${lead == null ? '' : '$lead: '}${item.title}$state',
      excludeSemantics: true,
      borderRadius: t.radius.card,
      onTap: onTap,
      child: Container(
        // The border is part of the inset: words stay in line with the next card's.
        padding: EdgeInsets.all(t.space.md + (on ? 0 : 4)),
        decoration: BoxDecoration(
          color: on ? c.accentTint : c.surfaceSunken,
          borderRadius: t.radius.card,
          border: Border.all(color: on ? c.accent : c.outline, width: on ? 5 : 1),
        ),
        child: Column(
          children: [
            if (lead != null) Text(lead!, style: (t.isPhone ? t.text.title : t.text.h1).copyWith(color: on ? c.accent : c.inkSecondary)),
            Expanded(
              child: LayoutBuilder(builder: (context, box) {
                final size = math.min(math.min(box.maxWidth, box.maxHeight) * 0.86, 420 * t.scale).floorToDouble();
                return Stack(
                  alignment: Alignment.center,
                  children: [
                    DEmoji(item.emoji ?? '⭐', size: size),
                    if (tapped) Align(alignment: Alignment.topRight, child: Icon(Icons.check_circle_rounded, color: c.success, size: math.max(36, size * 0.28))),
                  ],
                );
              }),
            ),
            SizedBox(height: t.space.sm),
            Text(item.title, style: t.isPhone ? t.text.kidBody : t.text.kidDisplay, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
    );
  }
}
