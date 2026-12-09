import 'package:dearth_core/dearth_core.dart';
import 'package:test/test.dart';

/// The grown-ups' view of a kid's Toybox (SPEC FR-TOY-06).
void main() {
  const day = 86400000, minute = 60000;
  // Seven days; the last starts at 6 * day.
  final starts = [for (var i = 0; i <= 7; i++) i * day];
  PlayRecord p(String game, String result, {int level = 1, int ms = minute, int dayIndex = 6}) => (game: game, level: level, result: result, durationMs: ms, atMs: dayIndex * day + 1000);
  LevelTally t(String game, {int level = 1, int wins = 0, int rounds = 0, int sessions = 0}) => (game: game, level: level, wins: wins, rounds: rounds, sessions: sessions);

  test('FR-TOY-06: time per day, plays and games: a visit left mid-round counts time, not a play', () {
    final i = toyboxInsights(
      week: [
        p('bubbles', 'win', ms: 2 * minute, dayIndex: 0),
        p('bubbles', 'miss', dayIndex: 0),
        p('paint', 'played', ms: 10 * minute, dayIndex: 3),
        p('farm', 'played', ms: 20 * minute),
        p('bubbles', 'win', dayIndex: 7),
        p('retired-game', 'win'),
      ],
      tallies: const [],
      games: kGames,
      dayStartsMs: starts,
    );
    expect(i.dayMs, [3 * minute, 0, 0, 10 * minute, 0, 0, 20 * minute], reason: 'outside the window and unknown games are left out');
    expect(i.totalMs, 33 * minute);
    expect(i.daysPlayed, 3);
    expect(i.plays, 3, reason: 'two Bubble Pop rounds and a painting session; the farm visit is time only');
    expect([for (final g in i.games) (g.game.id, g.plays)], [('farm', 0), ('paint', 1), ('bubbles', 2)], reason: 'most time first');
  });

  test('FR-TOY-06: skills come from the games played, most plays first; mastered is three wins at the top level', () {
    final i = toyboxInsights(
      week: [for (var n = 0; n < 4; n++) p('counting', 'win'), p('jigsaw', 'win'), p('shapes', 'played')],
      tallies: [
        t('counting', level: 4, wins: 2, rounds: 2),
        t('bubbles', level: 4, wins: 3, rounds: 5),
        t('memory', level: 6, wins: 3, rounds: 3),
        t('jigsaw', level: 7, wins: 2, rounds: 9),
        t('paint', level: 3, sessions: 40),
      ],
      games: kGames,
      dayStartsMs: starts,
    );
    expect([for (final s in i.skills) (s.skill, s.plays)], [('Number sense', 4), ('Spatial reasoning', 1), ('Cause and effect', 0), ('Working memory', 0)],
        reason: 'practiced this week first (a visit to Shape Sorter practices nothing), then skills mastered before');
    expect(i.skills.firstWhere((s) => s.skill == 'Cause and effect').masteredIn.map((g) => g.id), ['bubbles']);
    expect(i.skills.first.mastered, isFalse, reason: 'two wins at the top of Counting Garden are not three');
    expect(i.games.firstWhere((g) => g.game.id == 'jigsaw').mastered, isFalse);
  });

  test('FR-TOY-06: free play is never mastered, but a session counts as tried', () {
    final i = toyboxInsights(week: const [], tallies: [t('paint', level: 3, wins: 9, sessions: 9)], games: kGames, dayStartsMs: starts);
    expect(i.skills, isEmpty);
    expect(i.untried.map((g) => g.id), isNot(contains('paint')));
  });

  test('FR-TOY-06: not tried yet means no finished round or session, among the kid’s games only', () {
    final mine = [gameById('bubbles')!, gameById('farm')!, gameById('paint')!, gameById('jigsaw')!];
    final i = toyboxInsights(
      week: const [],
      tallies: [t('bubbles', rounds: 1), t('farm', sessions: 3), t('jigsaw', level: 2, sessions: 1, rounds: 1), t('counting', rounds: 4)],
      games: mine,
      dayStartsMs: starts,
    );
    expect(i.untried.map((g) => g.id), ['farm', 'paint'], reason: 'peeks into the farm are not plays; switched-off games are not listed');
    expect(i.totalMs, 0);
    expect(i.games, isEmpty);
  });

  test('play time reads like a grown-up would say it', () {
    expect(playTimeLabel(0), 'no time');
    expect(playTimeLabel(20000), 'under a minute');
    expect(playTimeLabel(25 * minute), '25 min');
    expect(playTimeLabel(60 * minute), '1 h');
    expect(playTimeLabel(80 * minute + 20000), '1 h 20 min');
  });
}
