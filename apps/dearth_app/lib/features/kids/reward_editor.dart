import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/grown_up.dart';
import '../../core/providers.dart';
import 'kids_editor_widgets.dart';
import 'kids_setup.dart';

Future<void> addReward(BuildContext context, WidgetRef ref) async {
  if (!await ensureGrownUp(context, ref, reason: 'Adding rewards needs a grown-up')) return;
  if (!context.mounted) return;
  final picked = await showDSheet<Object>(
    context,
    id: 'rewards.ideas',
    title: 'Add a reward',
    builder: (sheet) {
      final t = DTheme.of(sheet);
      return Column(
        children: [
          DListRow(id: 'rewards.idea.custom', leading: DEmoji('✨', size: 32 * t.scale), title: 'Something else', onTap: () => Navigator.of(sheet).pop(kBlankChoice)),
          for (final (i, idea) in kRewardIdeas.indexed)
            DListRow(
              id: 'rewards.idea.$i',
              leading: DEmoji(idea.$2, size: 32 * t.scale),
              title: idea.$1,
              subtitle: RewardKind.parse(idea.$3).label,
              onTap: () => Navigator.of(sheet).pop(idea),
            ),
        ],
      );
    },
  );
  if (picked == null || !context.mounted) return;
  final idea = picked is (String, String, String, int) ? picked : null;
  await showDSheet<void>(context, id: 'reward.editor', title: idea?.$1 ?? 'New reward', builder: (_) => _RewardEditor(idea: idea));
}

Future<void> editReward(BuildContext context, WidgetRef ref, Reward reward) async {
  if (!await ensureGrownUp(context, ref, reason: 'Changing rewards needs a grown-up')) return;
  if (!context.mounted) return;
  await showDSheet<void>(context, id: 'reward.editor', title: reward.title, builder: (_) => _RewardEditor(reward: reward));
}

class _RewardEditor extends ConsumerStatefulWidget {
  const _RewardEditor({this.reward, this.idea});
  final Reward? reward;
  final (String, String, String, int)? idea;

  @override
  ConsumerState<_RewardEditor> createState() => _RewardEditorState();
}

class _RewardEditorState extends ConsumerState<_RewardEditor> {
  late final _title = TextEditingController(text: widget.reward?.title ?? widget.idea?.$1 ?? '');
  late String _emoji = widget.reward?.emoji ?? widget.idea?.$2 ?? '🎁';
  late RewardKind _kind = RewardKind.parse(widget.reward?.kind ?? widget.idea?.$3);
  late int _cost = (widget.reward?.cost ?? widget.idea?.$4 ?? 10).clamp(1, 999);

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!await ensureGrownUp(context, ref, reason: 'Saving rewards needs a grown-up')) return;
    if (!mounted) return;
    if (_title.text.trim().isEmpty) {
      ref.read(toastProvider).show('Give the reward a name', emoji: '✏️');
      return;
    }
    final w = ref.read(writerProvider);
    await w.commit([w.op('rewards', widget.reward?.id ?? newId(), rewardFields(title: _title.text, emoji: _emoji, kind: _kind, cost: _cost))]);
    if (mounted) Navigator.of(context).maybePop();
    ref.read(toastProvider).show('Saved “${_title.text.trim()}”', emoji: _emoji);
  }

  Future<void> _delete() async {
    if (!await ensureGrownUp(context, ref, reason: 'Deleting rewards needs a grown-up')) return;
    if (!mounted) return;
    final r = widget.reward!;
    if (!await confirmDialog(context, title: 'Delete “${r.title}”?', confirmLabel: 'Delete', danger: true)) return;
    await ref.read(writerProvider).delete('rewards', r.id);
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            EmojiPickButton(emoji: _emoji, id: 'reward.emoji', onPick: (e) => setState(() => _emoji = e)),
            SizedBox(width: t.space.sm),
            Expanded(child: DTextField(id: 'reward.title', controller: _title, label: 'Reward', hint: 'Extra bedtime story')),
          ],
        ),
        const EditorLabel('Kind'),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DSegmented<RewardKind>(options: [for (final k in RewardKind.values) (k, k.label)], value: _kind, dense: true, idPrefix: 'reward.kind', onChanged: (k) => setState(() => _kind = k)),
        ),
        if (_kind != RewardKind.surprise)
          DListRow(
            title: _kind == RewardKind.family ? 'Jobs to reach it' : 'Stars it costs',
            trailing: DStepper(id: 'reward.cost', value: _cost, max: 999, onChanged: (v) => setState(() => _cost = v)),
          )
        else
          Padding(padding: EdgeInsets.only(top: t.space.sm), child: Text('Revealed when a reward jar fills up.', style: t.text.caption)),
        SizedBox(height: t.space.lg),
        Row(
          children: [
            if (widget.reward != null) DButton(label: 'Delete', icon: Icons.delete_outline_rounded, tone: DButtonTone.ghost, id: 'reward.delete', onPressed: _delete),
            const Spacer(),
            DButton(label: 'Save', icon: Icons.check_rounded, id: 'reward.save', onPressed: _save),
          ],
        ),
      ],
    );
  }
}
