import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/display_state.dart';
import '../../core/data/household.dart';
import '../../core/providers.dart';
import '../../core/sound.dart';
import '../kids/celebration.dart';
import 'games/registry.dart';
import 'toybox_data.dart';

final _log = Logger('Toybox');

/// What a game gets from the Toybox (SPEC FR-TOY-04/05/08): its level, a
/// random source, sounds at the Toybox's volume, and the round book-keeping.
/// Games draw and play; the host records, celebrates and keeps time.
class GameController {
  GameController._(this._state);
  final GameScreenState _state;

  GameInfo get game => _state.widget.game;
  Profile get kid => _state.widget.kid;

  /// The household's other names, people's and pets', as the family says
  /// them (a nickname when there is one): Name Zoo's cards.
  List<String> get family => [for (final p in _state.ref.read(familyProvider)) if (p.id != kid.id) p.nickname ?? p.name];

  /// Everyone in the household, the kid playing too (Who's That?'s faces).
  List<Profile> get people => _state.ref.read(familyProvider);

  /// Today's kind of day from the household's real forecast (Weather
  /// Dress-Up), by the rules What to wear uses; null without a forecast.
  DressWeather? get weather {
    final ref = _state.ref;
    final report = ref.read(weatherProvider).value;
    if (report == null) return null;
    final w = wearInputs(report, todayIso: ref.read(todayProvider).iso, nowMs: ref.read(householdTimeProvider).nowMs());
    return dressWeatherFor(feelsLikeC: w.feelsLikeC, precipProb: w.precipProb, precipMm: w.precipMm, snow: w.snow, windKph: w.windKph);
  }
  math.Random get random => _state._random;

  /// The screen as a round is dealt (safe in `initState`, unlike a lookup from
  /// the game's own context): a phone gets fewer, bigger things to touch, an
  /// upright screen a board that stands up.
  Size get _screen => _state.context.getInheritedWidgetOfExactType<MediaQuery>()!.data.size;
  bool get smallScreen => resolveDisplayClass(_screen) == DisplayClass.phone;
  bool get uprightScreen => _screen.height > _screen.width;

  /// The level this round is at.
  int get level => _state._level;

  /// Plays [sfx] at the Toybox's volume (capped by the grown-ups).
  void sound(Sfx sfx, {double volume = 1, double rate = 1}) => _state._sound(sfx, volume: volume, rate: rate);

  /// Speaks a voice clip at the Toybox's volume (letters, words, prompts).
  void say(String clip) => _state._say(clip);

  /// Whether the game may speak up by itself once more: twice after her last
  /// touch, anywhere on the screen, and then it waits for her. She may have
  /// walked off, and a wall that keeps talking is a nuisance. A game asks
  /// this each time a long pause would repeat its question.
  bool remindAgain() => _state._remindAgain();

  /// Called at every touch on the game's screen, wherever it lands.
  /// `RoundVoice` sets it, to start its pause over.
  VoidCallback? onTouch;

  /// What she made on an earlier visit, kept as [name] ([kKeptThings]); it's
  /// there from the first build.
  String? kept(String name) => _state._kept[name];

  /// Keeps [value] as [name] for her next visit (null: nothing to keep). Safe
  /// from a game's `dispose`.
  void keep(String name, String? value) => _state._keep(name, value);

  /// What leaving now makes of the round she's in, for a game whose rounds
  /// are long enough to walk out of; without it, only her time is recorded.
  String Function()? leaving;

  /// A gentle "try again": a soft sound, never a failure screen. The game
  /// shows its own hint.
  void cue() => sound(Sfx.nope, volume: 0.6);

  /// A round ended: records it, celebrates a win, and moves the ladder (the
  /// next round reads [level]). [level] overrides the round's level, for a
  /// mode played at its own (the music toy's echo game). A [calm] round
  /// isn't cheered: confetti would undo a calm-down.
  Future<void> finishRound(String result, {String? emoji, int? level, bool calm = false}) => _state._finishRound(result, emoji: emoji, level: level, calm: calm);
}

/// Builds one game's playfield.
typedef GameBuilder = Widget Function(GameController controller);

/// The white pill at the top of a game that shows what it asks ("look!",
/// "how many?", what the monster eats). Pictures, not words: she can't read
/// yet.
class GamePill extends StatelessWidget {
  const GamePill({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: t.space.lg, vertical: t.space.sm),
      decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.92), borderRadius: t.radius.pill, boxShadow: t.elevation.e1),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

/// Opens [game] full screen for [kid].
Future<void> openGame(BuildContext context, WidgetRef ref, GameInfo game, Profile kid) {
  unawaited(markGameSeen(ref, kid.id, game.id));
  return Navigator.of(context, rootNavigator: true).push<void>(PageRouteBuilder<void>(
    transitionDuration: DTheme.of(context).motion(DMotion.standard),
    pageBuilder: (_, _, _) => GameScreen(game: game, kid: kid),
    transitionsBuilder: (_, animation, _, child) => FadeTransition(opacity: animation, child: child),
  ));
}

/// Makes the random source a game deals from, once a visit. Tests give it a
/// seed (`kDeal` in `test/support/app_harness.dart`), so a round that passed
/// can't fail on another computer for being dealt differently.
final gameRandomProvider = Provider<math.Random Function()>((ref) => math.Random.new);

/// The frame every game runs in: a big home button back to the Toybox,
/// the time left when it's short, and a calm "Toybox is sleeping" ending
/// when the day's time is up (FR-TOY-05). A game left open closes when the
/// display goes to its photos or the night clock. Kid surface: nothing here
/// can change or delete anything (AGENTS.md rule 9).
class GameScreen extends ConsumerStatefulWidget {
  const GameScreen({super.key, required this.game, required this.kid});
  final GameInfo game;
  final Profile kid;

  @override
  ConsumerState<GameScreen> createState() => GameScreenState();
}

@visibleForTesting
class GameScreenState extends ConsumerState<GameScreen> {
  late final GameController _controller = GameController._(this);
  late final _random = ref.read(gameRandomProvider)();
  /// The kid's rounds of this game, stored and from this visit, oldest first.
  late final List<GameRound> _history = [...ref.read(gameRoundsProvider((widget.kid.id, widget.game.id)))];
  late int _level;

  /// Rounds cheered this visit. The celebration is gone in two seconds;
  /// this count stays, for screen readers and for tests on slow machines.
  int _cheers = 0;

  /// Rounds finished, cheered or not: lasting proof for tests that a round
  /// ended (a game's own "found it" passes in seconds; a miss isn't cheered).
  int _rounds = 0;

  @visibleForTesting
  int get debugLevel => _level;

  @visibleForTesting
  int get debugRounds => _rounds;

  /// Time played this visit that isn't in a recorded round yet.
  int _unrecordedFrom = 0;
  Timer? _clock;

  /// Her last touch on this screen (opening the game counts), and how often
  /// the game has spoken up by itself since.
  int _lastTouch = 0, _reminders = 0;

  /// The display has left the game: not a sound more from it.
  bool _left = false;

  /// Set only by the game's own leave path: system Back must not leave a kid
  /// surface (SPEC §11.10.6).
  bool _exiting = false;

  /// What she made that this game shows, loaded before the playfield is
  /// built (most games keep nothing and don't wait).
  Map<String, String> _kept = {};
  late bool _keptLoaded = !kKeptThings.containsKey(widget.game.id);

  /// Read once: a game's last save comes from its `dispose`, when [ref] is gone.
  late final DearthDb _db;
  bool _warned = false;
  bool _sleeping = false;
  Timer? _byeBye;

  /// Runs while a clip is being said. "Two more minutes!" waits for it, and
  /// what the game says meanwhile waits for "Two more minutes!": one voice
  /// plays at a time, and either would cut the other off.
  Timer? _talking;
  bool _warnNext = false, _warning = false;
  String? _held;

  /// The playfield, built once: the host's own state (cheers, the level,
  /// minutes left) changes as rounds end, and rebuilding the whole board
  /// then would cost a frame on a wall display right as the celebration
  /// starts. A game reads its level from the controller each round.
  late final Widget _playfield = switch (kGameBuilders[widget.game.id]) {
    final builder? => builder(_controller),
    null => Center(child: Text(widget.game.title, style: DTheme.of(context).text.kidTitle)),
  };

  int get _now => ref.read(householdTimeProvider).nowMs();
  int? get _pinned => ref.read(toyboxSettingsProvider).pinFor(widget.kid.id, widget.game.id);

  @override
  void initState() {
    super.initState();
    _db = ref.read(dbProvider);
    if (!_keptLoaded) unawaited(_loadKept());
    _level = startLevel(widget.game, _history, pinned: _pinned);
    _unrecordedFrom = _lastTouch = _now;
    ref.listenManual(displayProvider.select((d) => d.mode), (_, mode) {
      if (mode == DisplayMode.active || _left) return;
      _left = true;
      // The mode can change while widgets build (the night schedule), when a
      // route can't be taken away.
      scheduleMicrotask(_closeUnattended);
    });
    _clock = Timer.periodic(const Duration(seconds: 5), (_) => _checkTime());
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkTime());
  }

  @override
  void dispose() {
    _clock?.cancel();
    _byeBye?.cancel();
    _talking?.cancel();
    super.dispose();
  }

  Future<void> _loadKept() async {
    try {
      _kept = await loadKept(_db, widget.kid.id, widget.game.id);
    } catch (e, st) {
      // Without her last picture she can still paint.
      _log.warning('Reading what was kept for ${widget.game.id} failed', e, st);
    }
    if (mounted) setState(() => _keptLoaded = true);
  }

  void _keep(String name, String? value) {
    if (value == null) {
      _kept.remove(name);
    } else {
      _kept[name] = value;
    }
    unawaited(saveKept(_db, widget.kid.id, name, value).onError((e, st) => _log.warning('Keeping $name failed', e, st)));
  }

  /// How the round she walks out of counts. Not when the day's time ran out:
  /// that wasn't her choice. Asked once: leaving records twice.
  String _leftAs() {
    final leaving = _sleeping ? null : _controller.leaving;
    _controller.leaving = null;
    return leaving?.call() ?? GameResult.played;
  }

  void _touched(PointerEvent _) {
    _lastTouch = _now;
    _reminders = 0;
    _controller.onTouch?.call();
  }

  bool _remindAgain() => ++_reminders <= 2;

  void _sound(Sfx sfx, {double volume = 1, double rate = 1}) {
    final cap = ref.read(toyboxSettingsProvider).volume;
    if (cap <= 0 || _left) return;
    unawaited(ref.read(effectiveSoundProvider).play(sfx, volume: (volume * cap).clamp(0, 1), rate: rate));
  }

  /// The game says [clip]; not over the goodnight.
  void _say(String clip) {
    if (_sleeping) return;
    if (_warning) {
      _held = clip;
    } else {
      _speak(clip);
    }
  }

  void _speak(String clip) {
    final cap = ref.read(toyboxSettingsProvider).volume;
    if (cap <= 0 || _left) return;
    unawaited(ref.read(effectiveSoundProvider).say(clip, volume: cap));
    _talking?.cancel();
    _talking = Timer(afterVoice(clip, breath: const Duration(milliseconds: 150)), _said);
  }

  void _said() {
    final held = _held;
    _held = null;
    _warning = false;
    if (_warnNext) {
      _warnTwoMinutes();
    } else if (held != null) {
      _say(held);
    }
  }

  void _warnTwoMinutes() {
    _warnNext = _talking?.isActive ?? false;
    if (_warnNext || _sleeping) return;
    _speak(VoiceLine.twoMinutes);
    _warning = _talking?.isActive ?? false;
  }

  /// Records the time since the last record, up to [until] (now), as a round.
  /// A short visit to a free-play game is a peek, not a play; a [finished]
  /// round always counts.
  Future<void> _record(String result, {int? level, bool finished = false, int? until}) async {
    final now = until ?? _now;
    final ms = now - _unrecordedFrom;
    _unrecordedFrom = now;
    if (ms < 3000 && result == GameResult.played && !finished) return;
    await recordRound(ref, kidId: widget.kid.id, game: widget.game.id, level: level ?? _level, result: result, durationMs: ms);
  }

  Future<void> _finishRound(String result, {String? emoji, int? level, bool calm = false}) async {
    _history.add((level: level ?? _level, result: result));
    if (mounted) setState(() => _rounds++);
    if (result != GameResult.miss && !calm && mounted) {
      celebrate(context, emoji: emoji ?? widget.game.emoji, message: randomPraise(_random));
      _sound(Sfx.cheer);
      setState(() => _cheers++);
    }
    await _record(result, level: level, finished: true);
    if (mounted) setState(() => _level = startLevel(widget.game, _history, pinned: _pinned));
    _checkTime();
  }

  /// Warns two minutes before the day's Toybox time runs out, and puts the
  /// Toybox to sleep when it has (FR-TOY-05).
  void _checkTime() {
    if (!mounted || _sleeping) return;
    final s = ref.read(toyboxSettingsProvider);
    final time = ref.read(householdTimeProvider);
    final played = ref.read(playedTodayMsProvider(widget.kid.id)) + (_now - _unrecordedFrom);
    final left = minutesLeft(played, budgetMinutes: s.budgetMinutes);
    final closed = !toyboxOpen(time.minuteOfDay(time.nowMs()), opens: s.opens, closes: s.closes);
    if (left == 0 || closed) {
      unawaited(_record(widget.game.freePlay ? GameResult.played : GameResult.helped));
      setState(() => _sleeping = true);
      _sound(Sfx.sparkle, volume: 0.5);
      _speak(VoiceLine.sleeping);
      _byeBye = Timer(const Duration(seconds: 8), () {
        if (mounted) {
          _exiting = true;
          Navigator.of(context).pop();
        }
      });
    } else if (left != null && left <= 2 && !_warned) {
      setState(() => _warned = true);
      // With one left (a game opened late), the words would be wrong.
      if (left == 2) _warnTwoMinutes();
    }
  }

  /// The display went to its photos, the night clock or off with the game
  /// still open: she walked off. The game closes, so it can't play on
  /// underneath, and only the time up to her last touch is hers.
  void _closeUnattended() {
    if (!mounted) return;
    unawaited(_record(_leftAs(), until: _lastTouch));
    // Taken away, not popped: a pop's animation would stand still, half gone,
    // until someone woke the display.
    final route = ModalRoute.of(context);
    if (route != null) Navigator.of(context).removeRoute(route);
  }

  Future<void> _leave() async {
    await _record(_leftAs());
    if (!mounted) return;
    _exiting = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => Listener(behavior: HitTestBehavior.translucent, onPointerDown: _touched, onPointerUp: _touched, child: _screen(context));

  Widget _screen(BuildContext context) {
    final t = DTheme.of(context);
    final left = ref.watch(toyboxTimeProvider(widget.kid.id)).minutesLeft;
    // Keeps the forecast loaded for GameController.weather (Riverpod pauses
    // what nothing watches); only its arrival rebuilds.
    ref.watch(weatherProvider.select((w) => w.hasValue));
    return screenTid(
      'screen.game',
      PopScope(
        canPop: _exiting,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) unawaited(_record(_leftAs()));
        },
        child: Material(
          color: t.colors.surface,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned(
                left: 0,
                top: 0,
                width: 1,
                height: 1,
                child: tid('game.cheers', Semantics(label: _cheers == 1 ? '1 round cheered' : '$_cheers rounds cheered', excludeSemantics: true, child: const SizedBox.expand())),
              ),
              Positioned(
                left: 1,
                top: 0,
                width: 1,
                height: 1,
                child: tid('game.rounds', Semantics(label: _rounds == 1 ? '1 round finished' : '$_rounds rounds finished', excludeSemantics: true, child: const SizedBox.expand())),
              ),
              tid('game.${widget.game.id}', _keptLoaded ? _playfield : const SizedBox.expand()),
              Positioned(
                left: t.space.md,
                top: t.space.md,
                child: SafeArea(
                  child: DPressable(
                    id: 'game.home',
                    semanticLabel: 'Back to the Toybox',
                    excludeSemantics: true,
                    onTap: _leave,
                    borderRadius: t.radius.pill,
                    child: Container(
                      width: 72 * t.scale,
                      height: 72 * t.scale,
                      decoration: BoxDecoration(color: t.colors.surfaceRaised.withValues(alpha: 0.92), shape: BoxShape.circle, boxShadow: t.elevation.e1),
                      alignment: Alignment.center,
                      child: DEmoji('🏠', size: 38 * t.scale),
                    ),
                  ),
                ),
              ),
              if (_warned && left != null && left > 0)
                Positioned(
                  right: t.space.md,
                  top: t.space.md,
                  child: SafeArea(
                    child: tid(
                      'game.timeleft',
                      Container(
                        padding: EdgeInsets.symmetric(horizontal: t.space.md, vertical: t.space.xs),
                        decoration: BoxDecoration(color: t.colors.surfaceRaised.withValues(alpha: 0.92), borderRadius: t.radius.pill),
                        child: Text('⏳ $left more ${left == 1 ? 'minute' : 'minutes'}', style: t.text.title),
                      ),
                    ),
                  ),
                ),
              if (_sleeping) const _Sleeping(),
            ],
          ),
        ),
      ),
    );
  }
}

/// The day's Toybox time is up: a calm goodnight, then back to the launcher.
class _Sleeping extends StatelessWidget {
  const _Sleeping();

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Positioned.fill(
      child: tid(
        'game.sleeping',
        ColoredBox(
          color: const Color(0xFF1B1E3A).withValues(alpha: 0.94),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DEmoji('😴', size: 140 * t.scale),
                SizedBox(height: t.space.lg),
                Text('The Toybox is sleeping', style: t.text.kidTitle.copyWith(color: Colors.white)),
                SizedBox(height: t.space.sm),
                Text('See you next time!', style: t.text.title.copyWith(color: Colors.white70)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
