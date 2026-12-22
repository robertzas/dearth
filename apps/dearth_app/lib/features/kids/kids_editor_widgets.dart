import 'package:dearth_ui/dearth_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../calendar/event_editor.dart' show pickEmoji;
import 'kids_setup.dart';

/// Pictures for chores, routine steps and rewards.
const List<String> kKidEmojiChoices = [
  '🧸', '👟', '🧺', '🐶', '🍽️', '📚', '🧽', '🪴', '🧻', '🧦', '👕', '🛏️', '🖍️', '💧', '🍴', '🧼', //
  '👗', '🎒', '🛒', '🪶', '🚽', '🪥', '🛁', '🩳', '📖', '🤗', '🥣', '🧥', '🥤', '🎵', '🙌', '🌞', //
  '🌙', '🧹', '🗑️', '🐱', '🐟', '🌱', '🍎', '🥕', '🚗', '🎨', '🧩', '⚽', '🎹', '🎁', '⭐', '🏆', //
  '🛝', '🥞', '🍿', '🍕', '🦁', '⛺', '💃', '🧁', '🎈', '🍦',
];

/// Picker result for "start from scratch" (null means the sheet was dismissed).
const Object kBlankChoice = 'blank';

/// Section label inside an editor.
class EditorLabel extends StatelessWidget {
  const EditorLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Padding(
      padding: EdgeInsets.only(top: t.space.md, bottom: t.space.xs),
      child: Text(text.toUpperCase(), style: t.text.overline.copyWith(color: t.colors.inkSecondary)),
    );
  }
}

/// The emoji button at the start of an editor's title row.
class EmojiPickButton extends StatelessWidget {
  const EmojiPickButton({super.key, required this.emoji, required this.id, required this.onPick});
  final String emoji;
  final String id;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return DPressable(
      id: id,
      semanticLabel: 'Picture $emoji',
      excludeSemantics: true,
      borderRadius: t.radius.card,
      onTap: () async {
        final e = await pickEmoji(context, choices: kKidEmojiChoices, title: 'Pick a picture');
        if (e != null) onPick(e);
      },
      child: Container(
        width: 64 * t.scale,
        height: 64 * t.scale,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: t.colors.surfaceSunken, borderRadius: t.radius.card),
        child: DEmoji(emoji, size: 40 * t.scale),
      ),
    );
  }
}

/// Schedule picker shared by chores and routines.
class SchedulePicker extends StatelessWidget {
  const SchedulePicker({super.key, required this.kind, required this.days, required this.idPrefix, required this.onChanged});
  final ScheduleKind kind;
  final Set<int> days;
  final String idPrefix;
  final void Function(ScheduleKind kind, Set<int> days) onChanged;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DSegmented<ScheduleKind>(
            options: [for (final k in ScheduleKind.values) if (k != ScheduleKind.custom || kind == ScheduleKind.custom) (k, k.label)],
            value: kind,
            dense: true,
            idPrefix: idPrefix,
            onChanged: (k) => onChanged(k, k == ScheduleKind.days && days.isEmpty ? {DateTime.monday} : days),
          ),
        ),
        if (kind == ScheduleKind.days) ...[
          SizedBox(height: t.space.xs),
          Wrap(
            spacing: t.space.xxs,
            runSpacing: t.space.xxs,
            children: [
              for (var d = 1; d <= 7; d++)
                DChip(
                  label: kWeekdayShort[d - 1],
                  selected: days.contains(d),
                  dense: true,
                  id: '$idPrefix.day.$d',
                  onTap: () => onChanged(kind, days.contains(d) ? ({...days}..remove(d)) : {...days, d}),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
