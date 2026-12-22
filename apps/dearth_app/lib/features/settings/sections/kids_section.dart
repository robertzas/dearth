import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/grown_up.dart';
import '../../../core/data/household.dart';
import '../../../core/data/household_data.dart';
import '../../../core/providers.dart';
import '../../kids/chore_editor.dart';
import '../../kids/kids_data.dart';
import '../../kids/kids_setup.dart';
import '../../kids/reward_editor.dart';
import '../../kids/routine_editor.dart';
import '../settings_screen.dart';

/// Kids & chores (SPEC FR-KID-01/04/06/11/13/14): chores with the age-sorted
/// library, routines from templates, rewards, and each kid's jar, sticker
/// theme and star goal. Every change needs a grown-up.
class KidsSection extends ConsumerWidget {
  const KidsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final chores = ref.watch(choresProvider).value ?? const <Chore>[];
    final routines = ref.watch(routinesProvider).value ?? const <Routine>[];
    final rewards = ref.watch(rewardsProvider).value ?? const <Reward>[];
    final people = ref.watch(profileMapProvider);
    final kids = ref.watch(kidsProvider);
    String who(List<String> ids) => ids.isEmpty ? 'Anyone' : ids.map((id) => people[id]?.name ?? '?').join(', ');
    final sorted = [...chores]..sort((a, b) {
        final c = (a.adult ? 1 : 0).compareTo(b.adult ? 1 : 0);
        return c != 0 ? c : who(decodeStringList(a.assignees)).compareTo(who(decodeStringList(b.assignees)));
      });
    Widget plus() => Container(
          width: 40 * t.scale,
          height: 40 * t.scale,
          decoration: BoxDecoration(color: t.colors.accentTint, shape: BoxShape.circle),
          child: Icon(Icons.add_rounded, color: t.colors.accent),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          title: 'Chores',
          footer: 'Kids’ chores show on their chart and on Home; grown-ups’ chores on the Grown-ups tab.',
          children: [
            for (final c in sorted)
              DListRow(
                id: 'chores.${c.id}',
                leading: DEmoji(c.emoji ?? '⭐', size: 32 * t.scale),
                title: c.title,
                subtitle: [who(decodeStringList(c.assignees)), describeSchedule(c.rrule), if (describeRewards(c).isNotEmpty) describeRewards(c)].join(' · '),
                chevron: true,
                onTap: () => editChore(context, ref, c),
              ),
            DListRow(id: 'chores.add', title: 'Add a chore', leading: plus(), onTap: () => editChore(context, ref, null)),
            if (kids.isNotEmpty)
              DListRow(
                id: 'chores.ideas',
                title: 'Chore ideas by age',
                subtitle: 'Picture chores little ones can really do',
                leading: SizedBox(width: 40 * t.scale, child: Center(child: DEmoji('💡', size: 28 * t.scale))),
                onTap: () => showChoreIdeas(context, ref),
              ),
          ],
        ),
        SettingsGroup(
          title: 'Routines',
          footer: 'Picture steps kids run themselves, with optional timers.',
          children: [
            for (final r in routines)
              DListRow(
                id: 'routines.${r.id}',
                leading: DEmoji(r.emoji ?? '🌟', size: 32 * t.scale),
                title: r.title,
                subtitle: [
                  '${decodeSteps(r.steps).length} steps',
                  who(decodeStringList(r.profileIds)),
                  describeSchedule(r.rrule),
                  if (r.startTime != null) r.startTime!,
                ].join(' · '),
                chevron: true,
                onTap: () => editRoutine(context, ref, r),
              ),
            DListRow(id: 'routines.add', title: 'Add a routine', leading: plus(), onTap: () => addRoutine(context, ref)),
          ],
        ),
        SettingsGroup(
          title: 'Rewards',
          footer: 'Star-store rewards cost stars; jar surprises are revealed when a jar fills; a family goal fills from everyone’s jobs.',
          children: [
            for (final r in rewards)
              DListRow(
                id: 'rewards.${r.id}',
                leading: DEmoji(r.emoji ?? '🎁', size: 32 * t.scale),
                title: r.title,
                subtitle: [RewardKind.parse(r.kind).label, if (r.kind != RewardKind.surprise.id) '${r.cost} ${r.kind == RewardKind.family.id ? 'jobs' : '⭐'}'].join(' · '),
                chevron: true,
                onTap: () => editReward(context, ref, r),
              ),
            DListRow(id: 'rewards.add', title: 'Add a reward', leading: plus(), onTap: () => addReward(context, ref)),
          ],
        ),
        SettingsGroup(
          title: 'Jar, stickers & goals',
          children: [
            DListRow(
              title: 'Reward jar size',
              subtitle: 'Pom-poms that fill a jar',
              trailing: DStepper(
                id: 'kids.jarsize',
                value: ref.watch(jarCapacityProvider),
                min: 3,
                max: 30,
                onChanged: (v) => _setSetting(context, ref, 'kids.jarSize', v),
              ),
            ),
            for (final kid in kids) ...[
              DListRow(
                id: 'kids.theme.${kid.id}',
                title: '${kid.name}’s sticker book',
                subtitle: kStickerThemes[ref.watch(stickerThemeProvider(kid.id))]!.$1,
                leading: DEmoji(kStickerThemes[ref.watch(stickerThemeProvider(kid.id))]!.$3.first, size: 32 * t.scale),
                chevron: true,
                onTap: () => _pickTheme(context, ref, kid),
              ),
              if (kid.kidStage != KidStage.little)
                DListRow(
                  id: 'kids.goal.${kid.id}',
                  title: '${kid.name}’s star goal',
                  subtitle: ref.watch(kidGoalProvider(kid.id))?.title ?? 'Add a star-store reward first',
                  leading: DEmoji(ref.watch(kidGoalProvider(kid.id))?.emoji ?? '⭐', size: 32 * t.scale),
                  chevron: true,
                  onTap: () => _pickGoal(context, ref, kid),
                ),
            ],
          ],
        ),
      ],
    );
  }

  static Future<void> _setSetting(BuildContext context, WidgetRef ref, String key, Object? value) async {
    if (!await ensureGrownUp(context, ref, reason: 'Kids’ settings need a grown-up')) return;
    final w = ref.read(writerProvider);
    await w.commit([settingOp(w, key, value)]);
  }

  static Future<void> _pickTheme(BuildContext context, WidgetRef ref, Profile kid) async {
    final id = await showDSheet<String>(
      context,
      id: 'kids.theme.sheet',
      title: '${kid.name}’s sticker book',
      builder: (sheet) {
        final t = DTheme.of(sheet);
        return Column(
          children: [
            for (final MapEntry(key: id, value: (name, _, stickers)) in kStickerThemes.entries)
              DListRow(
                id: 'kids.theme.pick.$id',
                title: name,
                trailing: Text(stickers.take(5).join(' '), style: t.text.title),
                onTap: () => Navigator.of(sheet).pop(id),
              ),
          ],
        );
      },
    );
    if (id != null && context.mounted) await _setSetting(context, ref, 'kids.stickerTheme.${kid.id}', id);
  }

  static Future<void> _pickGoal(BuildContext context, WidgetRef ref, Profile kid) async {
    final store = [for (final r in ref.read(rewardsProvider).value ?? const <Reward>[]) if (r.kind == RewardKind.store.id) r];
    if (store.isEmpty) {
      ref.read(toastProvider).show('Add a star-store reward first', emoji: '⭐');
      return;
    }
    final id = await showDSheet<String>(
      context,
      id: 'kids.goal.sheet',
      title: '${kid.name}’s star goal',
      builder: (sheet) => Column(
        children: [
          for (final r in store)
            DListRow(
              id: 'kids.goal.pick.${r.id}',
              leading: DEmoji(r.emoji ?? '🎁', size: 32 * DTheme.of(sheet).scale),
              title: r.title,
              subtitle: '${r.cost} ⭐',
              onTap: () => Navigator.of(sheet).pop(r.id),
            ),
        ],
      ),
    );
    if (id != null && context.mounted) await _setSetting(context, ref, 'kids.goal.${kid.id}', id);
  }
}
