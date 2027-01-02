import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/grown_up.dart';
import '../../core/data/household.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../../shared/pickers.dart';
import 'kids_editor_widgets.dart';
import 'kids_setup.dart';

const List<int?> _timerChoices = [null, 20, 60, 120, 300];

String _timerLabel(int? s) => s == null ? 'No timer' : (s < 60 ? '$s s' : '${s ~/ 60} min');

Future<void> addRoutine(BuildContext context, WidgetRef ref) async {
  if (!await ensureGrownUp(context, ref, reason: 'Adding routines needs a grown-up')) return;
  if (!context.mounted) return;
  // A sentinel for "from scratch": dismissing the sheet also returns null.
  final choice = await showDSheet<Object>(
    context,
    id: 'routines.templates',
    title: 'Add a routine',
    builder: (sheet) {
      final t = DTheme.of(sheet);
      return Column(
        children: [
          for (final (i, tpl) in kRoutineTemplates.indexed)
            DListRow(
              id: 'routines.template.$i',
              leading: DEmoji(tpl.emoji, size: 32 * t.scale),
              title: tpl.title,
              subtitle: tpl.steps.map((s) => s.$2).join(' '),
              onTap: () => Navigator.of(sheet).pop(tpl),
            ),
          DListRow(id: 'routines.template.blank', leading: DEmoji('✨', size: 32 * t.scale), title: 'Start from scratch', onTap: () => Navigator.of(sheet).pop(kBlankChoice)),
        ],
      );
    },
  );
  if (choice == null || !context.mounted) return;
  final template = choice is RoutineTemplate ? choice : null;
  await showDSheet<void>(context, id: 'routine.editor', title: template?.title ?? 'New routine', builder: (_) => _RoutineEditor(template: template));
}

Future<void> editRoutine(BuildContext context, WidgetRef ref, Routine routine) async {
  if (!await ensureGrownUp(context, ref, reason: 'Changing routines needs a grown-up')) return;
  if (!context.mounted) return;
  await showDSheet<void>(context, id: 'routine.editor', title: routine.title, builder: (_) => _RoutineEditor(routine: routine));
}

class _RoutineEditor extends ConsumerStatefulWidget {
  const _RoutineEditor({this.routine, this.template});
  final Routine? routine;
  final RoutineTemplate? template;

  @override
  ConsumerState<_RoutineEditor> createState() => _RoutineEditorState();
}

class _RoutineEditorState extends ConsumerState<_RoutineEditor> {
  late final _title = TextEditingController(text: widget.routine?.title ?? widget.template?.title ?? '');
  late String _emoji = widget.routine?.emoji ?? widget.template?.emoji ?? '🌟';
  late final String _kind = widget.routine?.kind ?? widget.template?.kind ?? 'custom';
  late Set<String> _who = {...decodeStringList(widget.routine?.profileIds)};
  late ScheduleKind _schedule = scheduleOf(widget.routine?.rrule ?? 'FREQ=DAILY').$1;
  late Set<int> _days = scheduleOf(widget.routine?.rrule ?? 'FREQ=DAILY').$2;
  late String? _start = widget.routine?.startTime ?? widget.template?.startTime;
  late final List<RoutineStep> _steps = widget.routine != null ? decodeSteps(widget.routine!.steps) : (widget.template?.buildSteps() ?? []);
  late final List<TextEditingController> _stepText = [for (final s in _steps) TextEditingController(text: s.title)];

  @override
  void dispose() {
    _title.dispose();
    for (final c in _stepText) {
      c.dispose();
    }
    super.dispose();
  }

  RoutineStep _with(RoutineStep s, {String? emoji, int? timer, bool clearTimer = false}) => RoutineStep(
        id: s.id,
        title: s.title,
        emoji: emoji ?? s.emoji,
        timerSeconds: clearTimer ? null : (timer ?? s.timerSeconds),
        voiceLine: s.voiceLine,
        voiceBlob: s.voiceBlob,
        song: s.song,
      );

  void _move(int i, int by) => setState(() {
        final j = i + by;
        if (j < 0 || j >= _steps.length) return;
        _steps.insert(j, _steps.removeAt(i));
        _stepText.insert(j, _stepText.removeAt(i));
      });

  Future<void> _save() async {
    if (!await ensureGrownUp(context, ref, reason: 'Saving routines needs a grown-up')) return;
    if (!mounted) return;
    final title = _title.text.trim();
    if (title.isEmpty) {
      ref.read(toastProvider).show('Give the routine a name', emoji: '✏️');
      return;
    }
    final steps = [
      for (final (i, s) in _steps.indexed)
        if (_stepText[i].text.trim().isNotEmpty)
          RoutineStep(id: s.id, title: _stepText[i].text.trim(), emoji: s.emoji, timerSeconds: s.timerSeconds, voiceLine: s.voiceLine, voiceBlob: s.voiceBlob, song: s.song),
    ];
    if (steps.isEmpty) {
      ref.read(toastProvider).show('Add at least one step', emoji: '✏️');
      return;
    }
    final w = ref.read(writerProvider);
    final r = widget.routine;
    await w.commit([
      w.op('routines', r?.id ?? newId(), routineFields(
        title: title,
        emoji: _emoji,
        kind: _kind,
        profileIds: _who.toList(),
        steps: steps,
        rrule: scheduleRule(_schedule, days: _days, custom: r?.rrule),
        startTime: _start,
        anchorDate: r?.anchorDate ?? ref.read(todayProvider).iso,
      )),
    ]);
    if (mounted) Navigator.of(context).maybePop();
    ref.read(toastProvider).show('Saved “$title”', emoji: _emoji);
  }

  Future<void> _delete() async {
    if (!await ensureGrownUp(context, ref, reason: 'Deleting routines needs a grown-up')) return;
    if (!mounted) return;
    final r = widget.routine!;
    if (!await confirmDialog(context, title: 'Delete “${r.title}”?', confirmLabel: 'Delete', danger: true)) return;
    await ref.read(writerProvider).delete('routines', r.id);
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final kids = ref.watch(kidsProvider);
    final h24 = ref.watch(clock24Provider);
    String? startLabel() {
      final s = _start;
      if (s == null) return null;
      final parts = s.split(':');
      return formatTime(DateTime(2000, 1, 1, int.tryParse(parts.first) ?? 0, int.tryParse(parts.last) ?? 0), h24: h24);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            EmojiPickButton(emoji: _emoji, id: 'routine.emoji', onPick: (e) => setState(() => _emoji = e)),
            SizedBox(width: t.space.sm),
            Expanded(child: DTextField(id: 'routine.title', controller: _title, label: 'Routine', hint: 'Good morning')),
          ],
        ),
        const EditorLabel('For'),
        Wrap(
          spacing: t.space.xs,
          runSpacing: t.space.xs,
          children: [
            DChip(label: 'All kids', selected: _who.isEmpty, id: 'routine.who.all', onTap: () => setState(() => _who = {})),
            for (final k in kids)
              DChip(
                label: k.name,
                emoji: k.emoji,
                personColor: PersonColors.of(k.color, t.colors),
                selected: _who.contains(k.id),
                id: 'routine.who.${k.id}',
                onTap: () => setState(() => _who.contains(k.id) ? _who.remove(k.id) : _who.add(k.id)),
              ),
          ],
        ),
        const EditorLabel('When'),
        SchedulePicker(kind: _schedule, days: _days, idPrefix: 'routine.schedule', onChanged: (k, d) => setState(() {
              _schedule = k;
              _days = d;
            })),
        DListRow(
          id: 'routine.start',
          title: 'Starts at',
          subtitle: startLabel() ?? 'Any time',
          trailing: _start == null ? null : DIconButton(icon: Icons.close_rounded, label: 'No start time', tone: DButtonTone.ghost, onPressed: () => setState(() => _start = null)),
          onTap: () async {
            final parts = (_start ?? '07:00').split(':');
            final m = await pickTime(context, initial: (int.tryParse(parts.first) ?? 7) * 60 + (int.tryParse(parts.last) ?? 0), title: 'Starts at');
            if (m != null) setState(() => _start = '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}');
          },
        ),
        const EditorLabel('Steps'),
        for (final (i, s) in _steps.indexed)
          Padding(
            padding: EdgeInsets.only(bottom: t.space.xs),
            child: Row(
              children: [
                EmojiPickButton(emoji: s.emoji ?? '⭐', id: 'routine.step.$i.emoji', onPick: (e) => setState(() => _steps[i] = _with(s, emoji: e))),
                SizedBox(width: t.space.xs),
                Expanded(child: DTextField(id: 'routine.step.$i', controller: _stepText[i], hint: 'Step ${i + 1}')),
                SizedBox(width: t.space.xs),
                DChip(
                  label: _timerLabel(s.timerSeconds),
                  emoji: '⏱️',
                  dense: true,
                  selected: s.timerSeconds != null,
                  id: 'routine.step.$i.timer',
                  onTap: () => setState(() {
                    final next = _timerChoices[(_timerChoices.indexOf(s.timerSeconds) + 1) % _timerChoices.length];
                    _steps[i] = _with(s, timer: next, clearTimer: next == null);
                  }),
                ),
                DIconButton(icon: Icons.arrow_upward_rounded, label: 'Move up', tone: DButtonTone.ghost, onPressed: i == 0 ? null : () => _move(i, -1)),
                DIconButton(icon: Icons.arrow_downward_rounded, label: 'Move down', tone: DButtonTone.ghost, onPressed: i == _steps.length - 1 ? null : () => _move(i, 1)),
                DIconButton(
                  icon: Icons.delete_outline_rounded,
                  label: 'Remove step',
                  tone: DButtonTone.ghost,
                  id: 'routine.step.$i.remove',
                  onPressed: () => setState(() {
                    _steps.removeAt(i);
                    _stepText.removeAt(i).dispose();
                  }),
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: DButton(
            label: 'Add a step',
            icon: Icons.add_rounded,
            tone: DButtonTone.tonal,
            size: DButtonSize.sm,
            id: 'routine.step.add',
            onPressed: () => setState(() {
              _steps.add(RoutineStep(id: newId(), title: '', emoji: '⭐'));
              _stepText.add(TextEditingController());
            }),
          ),
        ),
        SizedBox(height: t.space.lg),
        Row(
          children: [
            if (widget.routine != null) DButton(label: 'Delete', icon: Icons.delete_outline_rounded, tone: DButtonTone.ghost, id: 'routine.delete', onPressed: _delete),
            const Spacer(),
            DButton(label: 'Save', icon: Icons.check_rounded, id: 'routine.save', onPressed: _save),
          ],
        ),
      ],
    );
  }
}
