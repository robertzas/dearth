import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/household.dart';
import '../../core/providers.dart';
import 'board.dart';
import 'kids_editor_widgets.dart';
import 'kids_ops.dart';

/// Makes a board and opens it (SPEC FR-KID-09/10). It asks for no PIN: a
/// parent does this one-handed in front of a toddler, a board replaces only
/// the board before it, and nothing it does can't be done again.
Future<void> makeBoard(BuildContext context, Profile kid, BoardKind kind) async {
  final made = await showDSheet<bool>(
    context,
    id: 'board.editor',
    title: kind == BoardKind.firstThen ? 'First, then' : 'You choose',
    builder: (_) => _BoardEditor(kid: kid, kind: kind),
  );
  if ((made ?? false) && context.mounted) await openBoard(context, kid);
}

/// The two ways to start a board, beside the routines.
class NewBoardTile extends StatelessWidget {
  const NewBoardTile({super.key, required this.kind, required this.kid});
  final BoardKind kind;
  final Profile kid;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final (emoji, title, hint) = switch (kind) {
      BoardKind.firstThen => ('👉', 'First, then', 'Two pictures in order'),
      BoardKind.choice => ('🤔', 'You choose', 'Two or three pictures'),
    };
    return DCard(
      id: 'kids.board.new.${kind.id}',
      semanticLabel: '$title. Make a board',
      padding: EdgeInsets.symmetric(horizontal: t.space.md, vertical: t.space.sm),
      onTap: () => makeBoard(context, kid, kind),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          DEmoji(emoji, size: 40 * t.scale),
          SizedBox(width: t.space.sm),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: t.text.bodyStrong, overflow: TextOverflow.ellipsis),
                Text(hint, style: t.text.caption, overflow: TextOverflow.ellipsis),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BoardEditor extends ConsumerStatefulWidget {
  const _BoardEditor({required this.kid, required this.kind});
  final Profile kid;
  final BoardKind kind;

  @override
  ConsumerState<_BoardEditor> createState() => _BoardEditorState();
}

class _BoardEditorState extends ConsumerState<_BoardEditor> {
  late final bool _choice = widget.kind == BoardKind.choice;
  late final List<(String, String)?> _slots = List.filled(_choice ? 3 : 2, null);
  BoardQuestion _question = kBoardQuestions.first;
  late final _ask = TextEditingController(text: _question.title);
  final _own = TextEditingController();
  String _ownEmoji = '⭐';
  bool _saving = false;

  @override
  void dispose() {
    _ask.dispose();
    _own.dispose();
    super.dispose();
  }

  List<(String, String)> get _chosen => [for (final s in _slots) ?s];

  /// Fills the first empty place, or replaces the last one.
  void _add(String title, String emoji) => setState(() {
        final free = _slots.indexOf(null);
        _slots[free < 0 ? _slots.length - 1 : free] = (title, emoji);
      });

  void _addOwn() {
    final title = _own.text.trim();
    if (title.isEmpty) return;
    // "banana" typed out still gets its picture (and its clip).
    _add(title, _ownEmoji == '⭐' ? boardEmoji(title) ?? _ownEmoji : _ownEmoji);
    _own.clear();
    setState(() => _ownEmoji = '⭐');
  }

  Future<void> _show() async {
    if (_saving) return;
    if (_chosen.length < 2) {
      ref.read(toastProvider).show('Pick two pictures first', emoji: '👇');
      return;
    }
    _saving = true;
    final w = ref.read(writerProvider);
    final asked = _ask.text.trim();
    await w.commit(showBoardOps(
      w.op,
      kidId: widget.kid.id,
      kind: widget.kind,
      title: _choice ? (asked.isEmpty ? kBoardQuestions.last.title : asked) : 'First, then',
      items: [for (final (title, emoji) in _chosen) RoutineStep(id: newId(), title: title, emoji: emoji)],
      date: ref.read(todayProvider),
    ));
    if (mounted) Navigator.of(context).pop(true);
  }

  String _slotLabel(int i) => _choice ? (i == 2 ? 'Or (if you like)' : (i == 0 ? 'This' : 'Or this')) : (i == 0 ? 'First' : 'Then');

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final pictures = _choice ? _question.pictures : [for (final p in kBoardPictures) (p.title, p.emoji)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_choice) ...[
          Wrap(
            spacing: t.space.xs,
            runSpacing: t.space.xs,
            children: [
              for (final q in kBoardQuestions)
                DChip(
                  label: q.title,
                  emoji: q.emoji,
                  selected: q.id == _question.id,
                  id: 'board.question.${q.id}',
                  onTap: () => setState(() {
                    _question = q;
                    _ask.text = q.title;
                  }),
                ),
            ],
          ),
          SizedBox(height: t.space.md),
          DTextField(id: 'board.question', controller: _ask, label: 'Question'),
          SizedBox(height: t.space.md),
        ],
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < _slots.length; i++) ...[
              if (i > 0) SizedBox(width: t.space.sm),
              Expanded(child: _Slot(index: i, label: _slotLabel(i), item: _slots[i], onClear: () => setState(() => _slots[i] = null))),
            ],
          ],
        ),
        SizedBox(height: t.space.md),
        // Never disabled: the web drops a node's id when its role changes.
        DButton(label: 'Show it', emoji: '👀', size: DButtonSize.lg, id: 'board.show', expand: true, onPressed: _show),
        const EditorLabel('Pictures'),
        Wrap(
          spacing: t.space.xs,
          runSpacing: t.space.xs,
          children: [
            for (final (title, emoji) in pictures)
              DPressable(
                id: 'board.picture.${voiceSlug(title)}',
                semanticLabel: title,
                excludeSemantics: true,
                borderRadius: t.radius.card,
                onTap: () => _add(title, emoji),
                child: Container(
                  width: 112 * t.scale,
                  padding: EdgeInsets.symmetric(horizontal: t.space.xs, vertical: t.space.sm),
                  decoration: BoxDecoration(color: t.colors.surfaceSunken, borderRadius: t.radius.card),
                  child: Column(
                    children: [
                      DEmoji(emoji, size: 44 * t.scale),
                      SizedBox(height: t.space.xs),
                      FittedBox(fit: BoxFit.scaleDown, child: Text(title, style: t.text.caption, maxLines: 1)),
                    ],
                  ),
                ),
              ),
          ],
        ),
        const EditorLabel('Your own'),
        Row(
          children: [
            EmojiPickButton(emoji: _ownEmoji, id: 'board.own.emoji', onPick: (e) => setState(() => _ownEmoji = e)),
            SizedBox(width: t.space.sm),
            Expanded(child: DTextField(id: 'board.own', controller: _own, hint: 'Grandma’s house', onSubmitted: (_) => _addOwn())),
            SizedBox(width: t.space.sm),
            DButton(label: 'Add', icon: Icons.add_rounded, tone: DButtonTone.tonal, id: 'board.own.add', onPressed: _addOwn),
          ],
        ),
      ],
    );
  }
}

/// A place on the board: empty, or a picture that a tap takes off again.
class _Slot extends StatelessWidget {
  const _Slot({required this.index, required this.label, required this.item, required this.onClear});
  final int index;
  final String label;
  final (String, String)? item;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final it = item;
    return DPressable(
      id: 'board.slot.$index',
      semanticLabel: it == null ? '$label: empty' : '$label: ${it.$1}. Tap to take it off',
      excludeSemantics: true,
      borderRadius: t.radius.card,
      // Never null: the web drops a node's id when its role changes.
      onTap: it == null ? () {} : onClear,
      child: Container(
        height: 148 * t.scale,
        padding: EdgeInsets.all(t.space.sm),
        decoration: BoxDecoration(
          color: it == null ? t.colors.surface : t.colors.accentTint,
          borderRadius: t.radius.card,
          border: Border.all(color: it == null ? t.colors.outline : t.colors.accent, width: 2),
        ),
        child: Column(
          children: [
            Text(label, style: t.text.caption, maxLines: 1, overflow: TextOverflow.ellipsis),
            Expanded(child: Center(child: it == null ? Icon(Icons.add_rounded, size: 36 * t.scale, color: t.colors.inkSecondary) : DEmoji(it.$2, size: 56 * t.scale))),
            Text(it?.$1 ?? '', style: t.text.label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
    );
  }
}
