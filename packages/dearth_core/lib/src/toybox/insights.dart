import 'package:meta/meta.dart';

import 'games.dart';

/// One game_events row as the grown-ups' view reads it: a finished round, a
/// free-play session, or the time of a visit left mid-round (`played`).
typedef PlayRecord = ({String game, int level, String result, int durationMs, int atMs});

/// A kid's rows of one game at one level, all time: [wins], finished rounds
/// ([rounds]: anything but `played`) and `played` rows ([sessions]).
typedef LevelTally = ({String game, int level, int wins, int rounds, int sessions});

/// Wins at a game's top level that make it mastered (the ladder's own streak:
/// three wins move a kid up, so three at the top mean she has outgrown it).
const int kMasteredWins = 3;

/// A game a kid played in the window.
@immutable
class GameWeek {
  const GameWeek(this.game, {required this.ms, required this.plays, required this.mastered});
  final GameInfo game;

  /// Time in it (rounds, sessions and visits).
  final int ms;

  /// Finished rounds, or sessions of a free-play game.
  final int plays;

  /// Won [kMasteredWins] times at its top level, ever.
  final bool mastered;
}

/// A skill from the games' catalog (GameInfo.skills): the window's plays of
/// the games that practice it, and the games where it is mastered.
@immutable
class SkillProgress {
  const SkillProgress(this.skill, {required this.plays, required this.practicedIn, required this.masteredIn});
  final String skill;
  final int plays;

  /// Games played in the window that practice it, most played first.
  final List<GameInfo> practicedIn;

  /// Games with this skill the kid has mastered (any time), catalog order.
  final List<GameInfo> masteredIn;
  bool get mastered => masteredIn.isNotEmpty;
}

/// One kid's Toybox for grown-ups (SPEC FR-TOY-06): the last days' time,
/// the games and skills behind it, and the games not tried yet.
@immutable
class ToyboxInsights {
  const ToyboxInsights({required this.dayMs, required this.plays, required this.games, required this.skills, required this.untried});

  /// Time played each day, oldest first (today last).
  final List<int> dayMs;
  int get totalMs => dayMs.fold(0, (a, b) => a + b);
  int get daysPlayed => dayMs.where((ms) => ms > 0).length;

  /// Finished rounds and free-play sessions in the window.
  final int plays;

  /// Games played in the window, most time first.
  final List<GameWeek> games;

  /// Skills practiced in the window (most plays first), then skills only
  /// mastered earlier (catalog order).
  final List<SkillProgress> skills;

  /// The kid's games (launcher order) with no finished round or session yet.
  final List<GameInfo> untried;
}

/// Whether a row is a play: a finished round, or a free-play game's session
/// (a round game's `played` row is only the time of a visit, as in the
/// launcher's order).
bool _isPlay(GameInfo? game, String result) => result != GameResult.played || (game?.freePlay ?? false);

/// Builds [ToyboxInsights] from the window's [week] rows, all-time
/// [tallies] and the kid's [games] (what their launcher shows). [dayStartsMs]
/// bounds the days: the start of each, then the end of the last (so seven
/// days take eight). Rows outside them, or of games no longer in the
/// catalog, are left out.
ToyboxInsights toyboxInsights({required List<PlayRecord> week, required List<LevelTally> tallies, required List<GameInfo> games, required List<int> dayStartsMs}) {
  final days = dayStartsMs.length - 1;
  final dayMs = List<int>.filled(days < 0 ? 0 : days, 0);
  final ms = <String, int>{}, plays = <String, int>{};
  var total = 0;
  for (final r in week) {
    final game = gameById(r.game);
    if (game == null || days <= 0 || r.atMs < dayStartsMs.first || r.atMs >= dayStartsMs.last) continue;
    var d = 0;
    while (r.atMs >= dayStartsMs[d + 1]) {
      d++;
    }
    dayMs[d] += r.durationMs;
    ms[r.game] = (ms[r.game] ?? 0) + r.durationMs;
    if (_isPlay(game, r.result)) {
      plays[r.game] = (plays[r.game] ?? 0) + 1;
      total++;
    } else {
      plays.putIfAbsent(r.game, () => 0);
    }
  }

  final tried = <String>{}, mastered = <String>{};
  for (final t in tallies) {
    final game = gameById(t.game);
    if (game == null) continue;
    if (t.rounds > 0 || (game.freePlay && t.sessions > 0)) tried.add(t.game);
    if (!game.freePlay && t.level >= game.levels && t.wins >= kMasteredWins) mastered.add(t.game);
  }

  final played = [for (final g in kGames) if (plays.containsKey(g.id)) GameWeek(g, ms: ms[g.id] ?? 0, plays: plays[g.id]!, mastered: mastered.contains(g.id))]
    ..sort((a, b) => b.ms != a.ms ? b.ms.compareTo(a.ms) : b.plays.compareTo(a.plays));

  final skillPlays = <String, int>{}, practiced = <String, List<GameWeek>>{}, masteredIn = <String, List<GameInfo>>{};
  for (final g in played) {
    if (g.plays == 0) continue;
    for (final s in g.game.skills) {
      skillPlays[s] = (skillPlays[s] ?? 0) + g.plays;
      practiced.putIfAbsent(s, () => []).add(g);
    }
  }
  for (final g in kGames) {
    if (!mastered.contains(g.id)) continue;
    for (final s in g.skills) {
      masteredIn.putIfAbsent(s, () => []).add(g);
    }
  }
  SkillProgress skill(String s) => SkillProgress(
        s,
        plays: skillPlays[s] ?? 0,
        practicedIn: [for (final g in (practiced[s] ?? const <GameWeek>[]).toList()..sort((a, b) => b.plays.compareTo(a.plays))) g.game],
        masteredIn: masteredIn[s] ?? const [],
      );
  final practicing = skillPlays.keys.toList()..sort((a, b) => skillPlays[b]!.compareTo(skillPlays[a]!));
  final skills = [for (final s in practicing) skill(s), for (final s in masteredIn.keys) if (!skillPlays.containsKey(s)) skill(s)];

  return ToyboxInsights(
    dayMs: dayMs,
    plays: total,
    games: played,
    skills: skills,
    untried: [for (final g in games) if (!tried.contains(g.id)) g],
  );
}

/// Play time for grown-ups: "under a minute", "25 min", "1 h", "1 h 20 min".
String playTimeLabel(int ms) {
  final minutes = (ms / 60000).round();
  if (minutes < 1) return ms > 0 ? 'under a minute' : 'no time';
  if (minutes < 60) return '$minutes min';
  final h = minutes ~/ 60, m = minutes % 60;
  return m == 0 ? '$h h' : '$h h $m min';
}
