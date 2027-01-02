import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/grown_up.dart';
import '../../core/data/household.dart';
import '../../core/data/household_data.dart';
import '../../core/providers.dart';
import 'kids_editor_widgets.dart';
import 'kids_setup.dart';

Future<void> editChore(BuildContext context, WidgetRef ref, Chore? chore) async {
  if (!await ensureGrownUp(context, ref, reason: 'Changing chores needs a grown-up')) return;
  if (!context.mounted) return;
  await showDSheet<void>(context, id: 'chore.editor', title: chore == null ? 'New chore' : chore.title, builder: (_) => _ChoreEditor(chore: chore));
}

class _ChoreEditor extends ConsumerStatefulWidget {
  const _ChoreEditor({this.chore});
  final Chore? chore;

  @override
  ConsumerState<_ChoreEditor> createState() => _ChoreEditorState();
}

class _ChoreEditorState extends ConsumerState<_ChoreEditor> {
  late final _title = TextEditingController(text: widget.chore?.title ?? '');
  late final _voice = TextEditingController(text: widget.chore?.voiceLine ?? '');
  late String _emoji = widget.chore?.emoji ?? '⭐';
  late Set<String> _who = {...decodeStringList(widget.chore?.assignees)};
  late ScheduleKind _kind = scheduleOf(widget.chore?.rrule ?? 'FREQ=DAILY').$1;
  late Set<int> _days = scheduleOf(widget.chore?.rrule ?? 'FREQ=DAILY').$2;
  late String _window = widget.chore?.timeWindow ?? 'any';
  late int _stars = widget.chore?.stars ?? 1;
  late bool _jar = (widget.chore?.jar ?? 1) > 0;
  late bool _sticker = widget.chore?.sticker ?? true;
  late bool _approval = widget.chore?.needsApproval ?? false;
  late bool _anyoneAdult = widget.chore?.adult ?? false;

  @override
  void dispose() {
    _title.dispose();
    _voice.dispose();
    super.dispose();
  }

  bool _isAdultChore(Map<String, Profile> people) {
    if (_who.isEmpty) return _anyoneAdult;
    return _who.every((id) => people[id]?.role != ProfileRole.child);
  }

  Future<void> _save() async {
    if (!await ensureGrownUp(context, ref, reason: 'Saving chores needs a grown-up')) return;
    if (!mounted) return;
    if (_title.text.trim().isEmpty) {
      ref.read(toastProvider).show('Give the chore a name', emoji: '✏️');
      return;
    }
    final people = ref.read(profileMapProvider);
    final w = ref.read(writerProvider);
    final c = widget.chore;
    await w.commit([
      w.op('chores', c?.id ?? newId(), choreFields(
        title: _title.text,
        emoji: _emoji,
        assignees: _who.toList(),
        rrule: scheduleRule(_kind, days: _days, custom: c?.rrule),
        window: _window,
        stars: _stars,
        jar: _jar,
        sticker: _sticker,
        needsApproval: _approval,
        adult: _isAdultChore(people),
        voiceLine: _voice.text,
        anchorDate: c?.anchorDate ?? ref.read(todayProvider).iso,
      )),
    ]);
    if (mounted) Navigator.of(context).maybePop();
    ref.read(toastProvider).show('Saved “${_title.text.trim()}”', emoji: _emoji);
  }

  Future<void> _delete() async {
    if (!await ensureGrownUp(context, ref, reason: 'Deleting chores needs a grown-up')) return;
    if (!mounted) return;
    final c = widget.chore!;
    if (!await confirmDialog(context, title: 'Delete “${c.title}”?', message: 'Past stars and stickers stay.', confirmLabel: 'Delete', danger: true)) return;
    final w = ref.read(writerProvider);
    await w.delete('chores', c.id);
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final family = [for (final p in ref.watch(familyProvider)) if (p.role != ProfileRole.pet) p];
    final people = ref.watch(profileMapProvider);
    final adult = _isAdultChore(people);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            EmojiPickButton(emoji: _emoji, id: 'chore.emoji', onPick: (e) => setState(() => _emoji = e)),
            SizedBox(width: t.space.sm),
            Expanded(child: DTextField(id: 'chore.title', controller: _title, label: 'Chore', hint: 'Shoes in the basket')),
          ],
        ),
        const EditorLabel('Who'),
        Wrap(
          spacing: t.space.xs,
          runSpacing: t.space.xs,
          children: [
            DChip(label: 'Anyone', emoji: '🙋', selected: _who.isEmpty, id: 'chore.who.anyone', onTap: () => setState(() => _who = {})),
            for (final p in family)
              DChip(
                label: p.name,
                emoji: p.emoji,
                personColor: PersonColors.of(p.color, t.colors),
                selected: _who.contains(p.id),
                id: 'chore.who.${p.id}',
                onTap: () => setState(() => _who.contains(p.id) ? _who.remove(p.id) : _who.add(p.id)),
              ),
          ],
        ),
        if (_who.isEmpty) DSwitchRow(id: 'chore.adult', title: 'A grown-ups’ chore', subtitle: 'Shows on the Grown-ups tab instead of kids’ charts', value: _anyoneAdult, onChanged: (v) => setState(() => _anyoneAdult = v)),
        const EditorLabel('When'),
        SchedulePicker(kind: _kind, days: _days, idPrefix: 'chore.schedule', onChanged: (k, d) => setState(() {
              _kind = k;
              _days = d;
            })),
        SizedBox(height: t.space.sm),
        DSegmented<String>(options: kTimeWindows, value: _window, dense: true, idPrefix: 'chore.window', onChanged: (v) => setState(() => _window = v)),
        if (!adult) ...[
          const EditorLabel('Rewards'),
          DListRow(title: 'Stars', subtitle: 'For Preschool and up', trailing: DStepper(id: 'chore.stars', value: _stars, min: 0, max: 5, onChanged: (v) => setState(() => _stars = v))),
          DSwitchRow(id: 'chore.jar', title: 'A pom-pom for the jar', value: _jar, onChanged: (v) => setState(() => _jar = v)),
          DSwitchRow(id: 'chore.sticker', title: 'A sticker to place', value: _sticker, onChanged: (v) => setState(() => _sticker = v)),
          DSwitchRow(id: 'chore.approval', title: 'Needs a grown-up’s OK', subtitle: 'Rewards come after approval', value: _approval, onChanged: (v) => setState(() => _approval = v)),
          const EditorLabel('Voice prompt'),
          DTextField(id: 'chore.voice', controller: _voice, hint: 'What to say, like “Shoes go in the basket!”'),
        ],
        SizedBox(height: t.space.lg),
        Row(
          children: [
            if (widget.chore != null) DButton(label: 'Delete', icon: Icons.delete_outline_rounded, tone: DButtonTone.ghost, id: 'chore.delete', onPressed: _delete),
            const Spacer(),
            DButton(label: 'Save', icon: Icons.check_rounded, id: 'chore.save', onPressed: _save),
          ],
        ),
      ],
    );
  }
}

/// The age-sorted chore library (SPEC FR-KID-04).
Future<void> showChoreIdeas(BuildContext context, WidgetRef ref) async {
  if (!await ensureGrownUp(context, ref, reason: 'Adding chores needs a grown-up')) return;
  if (!context.mounted) return;
  await showDSheet<void>(context, id: 'chores.ideas.sheet', title: 'Chore ideas', builder: (_) => const _ChoreIdeas());
}

class _ChoreIdeas extends ConsumerStatefulWidget {
  const _ChoreIdeas();

  @override
  ConsumerState<_ChoreIdeas> createState() => _ChoreIdeasState();
}

class _ChoreIdeasState extends ConsumerState<_ChoreIdeas> {
  String? _kidId;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final kids = ref.watch(kidsProvider);
    if (kids.isEmpty) return Text('Add a kid in People first.', style: t.text.body);
    final kid = kids.firstWhere((k) => k.id == _kidId, orElse: () => kids.first);
    final mine = [
      for (final c in ref.watch(choresProvider).value ?? const <Chore>[])
        if (decodeStringList(c.assignees).contains(kid.id)) c.title,
    ];
    final ideas = choreIdeasFor(ageOn(kid.birthday, ref.watch(todayProvider)), existingTitles: mine);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (kids.length > 1) ...[
          DSegmented<String>(options: [for (final k in kids) (k.id, k.name)], value: kid.id, idPrefix: 'chores.ideas.kid', onChanged: (v) => setState(() => _kidId = v)),
          SizedBox(height: t.space.sm),
        ],
        if (ideas.isEmpty) Text('${kid.name} has every chore for their age. 🌟', style: t.text.body),
        for (final (i, idea) in ideas.indexed)
          DListRow(
            id: 'chores.idea.$i',
            leading: DEmoji(idea.emoji, size: 32 * t.scale),
            title: idea.title,
            subtitle: 'Age ${idea.minAge % 1 == 0 ? idea.minAge.toInt() : idea.minAge}+ · ${describeSchedule(idea.rrule)}',
            trailing: Icon(Icons.add_circle_outline_rounded, color: t.colors.accent),
            onTap: () async {
              if (!await ensureGrownUp(context, ref, reason: 'Adding chores needs a grown-up')) return;
              if (!mounted) return;
              final w = ref.read(writerProvider);
              await w.commit([w.op('chores', newId(), choreFromTemplate(idea, kidId: kid.id, anchorDate: ref.read(todayProvider).iso))]);
              ref.read(toastProvider).show('Added “${idea.title}” for ${kid.name}', emoji: idea.emoji);
            },
          ),
      ],
    );
  }
}
