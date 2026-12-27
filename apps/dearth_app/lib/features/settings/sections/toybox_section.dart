import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/grown_up.dart';
import '../../../core/data/household.dart';
import '../../../core/providers.dart';
import '../../toybox/games/registry.dart';
import '../../toybox/toybox_data.dart';
import '../../toybox/toybox_screen.dart';
import '../settings_screen.dart';

/// Toybox (SPEC FR-TOY-04/05/06): what each kid has been playing, which
/// games are on, how long and when kids can play, how loud, and levels a
/// grown-up wants to hold. Every change needs a grown-up.
class ToyboxSection extends ConsumerStatefulWidget {
  const ToyboxSection({super.key});

  @override
  ConsumerState<ToyboxSection> createState() => _ToyboxSectionState();
}

class _ToyboxSectionState extends ConsumerState<ToyboxSection> {
  String? _kid;

  Future<void> _save(ToyboxSettings Function(ToyboxSettings s) change) async {
    if (ref.read(restrictedWriteRoleProvider)) {
      ref.read(toastProvider).show('Toybox rules are managed on the Hub’s admin display', emoji: '🔒', tone: DBannerTone.warning);
      return;
    }
    if (!await ensureGrownUp(context, ref, reason: 'The Toybox settings are for grown-ups')) return;
    final next = change(ref.read(toyboxSettingsProvider));
    await runSettingsWrite(ref, () => saveToyboxSettings(ref, next));
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final s = ref.watch(toyboxSettingsProvider);
    final kids = ref.watch(kidsProvider);
    final kid = kids.where((k) => k.id == _kid).firstOrNull ?? kids.firstOrNull;
    final months = kid == null ? 0 : ref.watch(kidMonthsProvider(kid.id));
    if (ref.watch(restrictedWriteRoleProvider)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const DBanner(
            id: 'toybox.restricted',
            title: 'Toybox rules are managed on the Hub’s admin display',
            message: 'Time limits, games, hours, volume and pinned levels can be changed there. This display still shows what each kid played.',
            emoji: '🔒',
          ),
          if (kid != null) ...[SizedBox(height: t.space.lg), _KidInsights(kid: kid)],
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          title: 'Time',
          footer: 'When time runs out, a game says goodnight and the Toybox sleeps until tomorrow. Kids get a two-minute warning.',
          children: [
            ChoiceRow<int?>(
              title: 'Each day',
              idPrefix: 'toybox.budget',
              options: const [(null, 'No limit'), (15, '15 min'), (30, '30 min'), (45, '45 min'), (60, '1 hour')],
              value: s.budgetMinutes,
              onChanged: (v) => _save((s) => s.copyWith(budgetMinutes: () => v)),
            ),
            ChoiceRow<(String?, String?)>(
              title: 'Open',
              subtitle: 'Closes at bedtime',
              idPrefix: 'toybox.hours',
              options: const [((null, null), 'Any time'), (('07:00', '19:00'), '7 am – 7 pm'), (('08:00', '18:00'), '8 am – 6 pm'), (('09:00', '17:00'), '9 am – 5 pm')],
              value: (s.opens, s.closes),
              onChanged: (v) => _save((s) => s.copyWith(hours: v)),
            ),
            ChoiceRow<double>(
              title: 'Volume',
              idPrefix: 'toybox.volume',
              options: const [(0, 'Silent'), (0.4, 'Quiet'), (0.7, 'Medium'), (1, 'Full')],
              value: const [0.0, 0.4, 0.7, 1.0].reduce((a, b) => (a - s.volume).abs() < (b - s.volume).abs() ? a : b),
              onChanged: (v) => _save((s) => s.copyWith(volume: v)),
            ),
          ],
        ),
        if (kid != null) ...[
          if (kids.length > 1)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: t.space.md, vertical: t.space.sm),
              child: Align(
                alignment: Alignment.centerLeft,
                child: DSegmented<String>(idPrefix: 'toybox.kid', options: [for (final k in kids) (k.id, k.name)], value: kid.id, onChanged: (v) => setState(() => _kid = v)),
              ),
            ),
          _KidInsights(kid: kid),
          SettingsGroup(
            title: '${kid.name}’s games',
            footer: 'Every game is on. The ones that suit ${kid.name}’s age come first; the rest are there to try. Switch one off to hide it.',
            children: [
              for (final g in kGames.where((g) => kGameBuilders.containsKey(g.id)))
                _GameSwitch(game: g, kid: kid, months: months, settings: s, onChanged: (on) => _save((s) => s.withGame(kid.id, g.id, on: on))),
            ],
          ),
          SettingsGroup(
            title: '${kid.name}’s levels',
            footer: 'Games move up after three wins (a hint in between is fine) and ease off after three misses in a row. Pin a level to hold it.',
            children: [
              for (final g in kGames.where((g) => kGameBuilders.containsKey(g.id)))
                ChoiceRow<int?>(
                  title: '${g.emoji} ${g.title}',
                  subtitle: 'Now at level ${ref.watch(gameLevelProvider((kid.id, g.id)))} of ${g.levels}',
                  idPrefix: 'toybox.pin.${g.id}',
                  options: [(null, 'Auto'), for (var l = 1; l <= g.levels; l++) (l, '$l')],
                  value: s.pinFor(kid.id, g.id),
                  onChanged: (v) => _save((s) {
                    final pins = {...s.pins}..remove('${kid.id}.${g.id}');
                    if (v != null) pins['${kid.id}.${g.id}'] = v;
                    return s.copyWith(pins: pins);
                  }),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

/// A game's switch for one kid: on when they see it in their Toybox.
class _GameSwitch extends StatelessWidget {
  const _GameSwitch({required this.game, required this.kid, required this.months, required this.settings, required this.onChanged});
  final GameInfo game;
  final Profile kid;
  final int months;
  final ToyboxSettings settings;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final suits = game.minMonths <= months;
    final on = !settings.offFor(kid.id).contains(game.id);
    final age = '${game.minMonths ~/ 12}${game.minMonths % 12 == 6 ? '½' : ''}+';
    return DSwitchRow(
      id: 'toybox.on.${game.id}',
      leading: GameIcon(game, size: 28 * t.scale),
      title: game.title,
      subtitle: '$age · ${game.skills.join(', ')}${suits ? '' : ' · a stretch for ${kid.name} now'}',
      value: on,
      onChanged: onChanged,
    );
  }
}


String _count(int n, String word) => '$n $word${n == 1 ? '' : 's'}';

/// A kid's Toybox at a glance for grown-ups (SPEC FR-TOY-06): the last
/// seven days, the games and skills behind them, and what's not tried yet.
/// Read-only: nothing here needs a grown-up.
class _KidInsights extends ConsumerWidget {
  const _KidInsights({required this.kid});
  final Profile kid;

  /// The most games and skills listed; the rest are counted.
  static const int _rows = 8;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final i = ref.watch(toyboxInsightsProvider(kid.id));
    if (i == null) return const SizedBox.shrink();
    final name = kid.name;
    final firstDay = ref.watch(todayProvider).addDays(1 - i.dayMs.length);
    final summary = i.totalMs == 0
        ? (title: 'No games in the last seven days', subtitle: 'Rounds show up here as $name plays, on every display.')
        : (
            title: '${playTimeLabel(i.totalMs)} · ${_count(i.plays, 'round')}',
            subtitle: 'Played on ${i.daysPlayed} of the last 7 days · ${_count(i.games.length, 'game')}',
          );
    final games = i.games.take(_rows).toList();
    final skills = i.skills.take(_rows).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          title: '$name’s week',
          footer: 'The last seven days, on every display. Mastered means three wins at a game’s top level.',
          children: [
            _ReadRow(id: 'toybox.week.summary', title: summary.title, subtitle: summary.subtitle, trailing: i.totalMs == 0 ? null : _WeekBars(dayMs: i.dayMs, firstDay: firstDay)),
            for (final g in games)
              _ReadRow(
                id: 'toybox.week.game.${g.game.id}',
                leading: GameIcon(g.game, size: 28 * t.scale),
                title: g.game.title,
                subtitle: [
                  playTimeLabel(g.ms),
                  if (g.plays > 0) _count(g.plays, g.game.freePlay ? 'session' : 'round') else 'opened, no round finished',
                  if (g.mastered) 'mastered' else 'level ${ref.watch(gameLevelProvider((kid.id, g.game.id)))} of ${g.game.levels}',
                ].join(' · '),
              ),
            if (i.games.length > games.length) _ReadRow(id: 'toybox.week.more', title: 'And ${_count(i.games.length - games.length, 'more game')}', subtitle: [for (final g in i.games.skip(_rows)) g.game.title].join(', ')),
          ],
        ),
        if (skills.isNotEmpty)
          SettingsGroup(
            title: '$name’s skills',
            footer: 'Each game practices the skills listed beside it below.',
            children: [
              for (final s in skills)
                _ReadRow(
                  id: 'toybox.skill.${s.skill.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-')}',
                  title: s.skill,
                  subtitle: [
                    if (s.plays > 0) '${_count(s.plays, 'round')} in ${s.practicedIn.map((g) => g.title).join(', ')}',
                    if (s.mastered) 'mastered in ${s.masteredIn.map((g) => g.title).join(', ')}',
                  ].join(' · '),
                  trailing: s.mastered ? const _MasteredPill() : null,
                ),
            ],
          ),
        if (i.untried.isNotEmpty)
          SettingsGroup(
            title: 'Not tried yet',
            footer: 'New games lead $name’s Toybox until tried.',
            children: [
              _ReadRow(id: 'toybox.untried', title: '${_count(i.untried.length, 'game')} $name hasn’t played', subtitle: i.untried.map((g) => g.title).join(', ')),
            ],
          ),
      ],
    );
  }
}

/// A read-only row whose test id carries its words (AGENTS rule 10).
class _ReadRow extends StatelessWidget {
  const _ReadRow({required this.id, required this.title, required this.subtitle, this.leading, this.trailing});
  final String id;
  final String title;
  final String subtitle;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => tid(
        id,
        Semantics(
          label: subtitle.isEmpty ? title : '$title, $subtitle',
          excludeSemantics: true,
          child: DListRow(title: title, subtitle: subtitle.isEmpty ? null : subtitle, leading: leading, trailing: trailing),
        ),
      );
}

/// Seven small flat bars, one a day, today last.
class _WeekBars extends StatelessWidget {
  const _WeekBars({required this.dayMs, required this.firstDay});
  final List<int> dayMs;
  final LocalDate firstDay;

  static const _letters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final top = dayMs.fold(0, (a, b) => a > b ? a : b);
    final tall = 32 * t.scale;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var d = 0; d < dayMs.length; d++)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 2 * t.scale),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 10 * t.scale,
                  height: tall,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(
                      height: dayMs[d] == 0 || top == 0 ? 2 * t.scale : (tall * dayMs[d] / top).clamp(3 * t.scale, tall),
                      decoration: BoxDecoration(color: dayMs[d] == 0 ? t.colors.inkTertiary : t.colors.accent, borderRadius: BorderRadius.circular(3 * t.scale)),
                    ),
                  ),
                ),
                SizedBox(height: 2 * t.scale),
                Text(_letters[firstDay.addDays(d).weekday - 1], style: t.text.caption),
              ],
            ),
          ),
      ],
    );
  }
}

class _MasteredPill extends StatelessWidget {
  const _MasteredPill();

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: t.space.sm, vertical: 2 * t.scale),
      decoration: BoxDecoration(color: t.colors.accentTint, borderRadius: t.radius.pill),
      child: Text('Mastered', style: t.text.caption.copyWith(color: t.colors.accent, fontWeight: FontWeight.w700)),
    );
  }
}
