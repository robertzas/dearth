import 'package:meta/meta.dart';

import '../db/database.dart';
import '../time/local_date.dart';
import '../toybox/words.dart';
import '../util/ids.dart';
import '../util/json.dart';
import 'kids.dart';

// First–Then and choice boards (SPEC FR-KID-09/10): two or three big
// pictures a parent puts up on the spot. A kid has one board at a time. It is
// a `routines` row that never comes due (`active` false, so no list, timeline
// or older app shows it as a routine), and what she taps is that row's run for
// the day: a kid's-room display may write runs, but not routines or settings
// (SPEC §8.5). A board lasts the day it was made.

enum BoardKind {
  firstThen('first_then'),
  choice('choice');

  const BoardKind(this.id);

  /// The row's `kind`.
  final String id;

  static BoardKind? parse(String? id) => values.where((k) => k.id == id).firstOrNull;
}

/// The one board row a kid has: a new board overwrites it, so displays that
/// were offline agree on which board is up.
String kidBoardId(String kidId) => stableId('kid_board', [kidId]);

/// The board up for a kid, with what she has tapped.
@immutable
class KidBoard {
  const KidBoard({required this.kind, required this.title, required this.items, this.tapped = const []});

  /// The board in [row] on [today], or null: none, put away, or from another
  /// day. [run] is the row's run for [today].
  static KidBoard? of(Routine? row, RoutineRun? run, LocalDate today) {
    final kind = BoardKind.parse(row?.kind);
    if (row == null || kind == null || row.deleted || row.anchorDate != today.iso) return null;
    final items = decodeSteps(row.steps);
    if (items.length < 2) return null;
    // An earlier board of the day shares the run: its items had other ids.
    final done = run == null || run.deleted ? const <String>[] : decodeStringList(run.doneSteps);
    return KidBoard(kind: kind, title: row.title, items: items, tapped: [for (final i in items) if (done.contains(i.id)) i.id]);
  }

  final BoardKind kind;

  /// What a choice board asks ("Which book?").
  final String title;
  final List<RoutineStep> items;

  /// The items done so far (First–Then), or the one she picked.
  final List<String> tapped;

  bool isTapped(int i) => tapped.contains(items[i].id);

  /// First–Then: the card that's on now; [items]' length when all are done.
  int get current {
    final i = items.indexWhere((s) => !tapped.contains(s.id));
    return i < 0 ? items.length : i;
  }

  /// First–Then: everything is done. A choice stays open to a change of mind.
  bool get finished => kind == BoardKind.firstThen && current == items.length;

  /// Choice: what she picked.
  RoutineStep? get picked => kind == BoardKind.choice ? items.where((s) => tapped.contains(s.id)).firstOrNull : null;

  /// What is tapped after a tap on card [i], or null when the tap changes
  /// nothing. First–Then: the card that's on gets done, a done one comes back,
  /// and "then" has to wait for "first". Choice: the tap is the pick.
  List<String>? tap(int i) => switch (kind) {
        BoardKind.choice => isTapped(i) ? null : [items[i].id],
        BoardKind.firstThen when i > current => null,
        BoardKind.firstThen => [for (final s in items.take(i == current ? i + 1 : i)) s.id],
      };
}

// ─────────────────────────────── Pictures ──────────────────────────────────

/// Something to put on a board, with the clip that says it.
@immutable
class BoardPicture {
  const BoardPicture(this.title, this.emoji, this.line);
  final String title;
  final String emoji;

  /// What the voice says ("Brush your teeth!").
  final String line;

  String get clip => 'board_do_${voiceSlug(title)}';
}

/// Things to do, the "first" ones before the "then" ones.
const List<BoardPicture> kBoardPictures = [
  BoardPicture('Brush teeth', '🪥', 'Brush your teeth!'),
  BoardPicture('Wash hands', '🧼', 'Wash your hands!'),
  BoardPicture('Potty', '🚽', 'Potty time!'),
  BoardPicture('Get dressed', '👕', "Let's get dressed!"),
  BoardPicture('Shoes on', '👟', 'Put your shoes on!'),
  BoardPicture('Jacket on', '🧥', 'Put your jacket on!'),
  BoardPicture('Clean up', '🧺', 'Clean up the toys!'),
  BoardPicture('Eat', '🍽️', 'Time to eat!'),
  BoardPicture('Bath', '🛁', 'Bath time!'),
  BoardPicture('Pajamas', '🩳', 'Put your pajamas on!'),
  BoardPicture('Nap', '😴', 'Nap time!'),
  BoardPicture('Car ride', '🚗', 'Ride in the car!'),
  BoardPicture('Story', '📖', 'Story time!'),
  BoardPicture('Snack', '🥨', 'Snack time!'),
  BoardPicture('Playground', '🛝', 'Go to the playground!'),
  BoardPicture('Play outside', '🌳', "Let's play outside!"),
  BoardPicture('Blocks', '🧱', 'Play with blocks!'),
  BoardPicture('Draw', '🖍️', 'Draw a picture!'),
  BoardPicture('Puzzle', '🧩', "Let's do a puzzle!"),
  BoardPicture('Play ball', '⚽', "Let's play ball!"),
  BoardPicture('Bubbles', '🫧', "Let's blow bubbles!"),
  BoardPicture('Dance', '💃', "Let's have a dance party!"),
  BoardPicture('Sing', '🎵', "Let's sing a song!"),
  BoardPicture('Movie', '🍿', "Let's watch a movie!"),
  BoardPicture('Cuddle', '🤗', 'Cuddle time!'),
];

/// A question for a choice board, with pictures that answer it: things to do
/// by title, anything else a picture word the voice already knows.
@immutable
class BoardQuestion {
  const BoardQuestion(this.id, this.title, this.emoji, this.options);
  final String id;
  final String title;
  final String emoji;

  /// Titles; empty: every thing to do.
  final List<String> options;

  String get clip => 'board_ask_$id';

  /// The choices to offer, as (title, picture).
  List<(String, String)> get pictures => options.isEmpty
      ? [for (final p in kBoardPictures) (p.title, p.emoji)]
      : [for (final o in options) (o, boardEmoji(o) ?? (throw ArgumentError.value(o, 'option', 'no picture')))];
}

const List<BoardQuestion> kBoardQuestions = [
  BoardQuestion('play', 'What should we play?', '🧸', ['Blocks', 'Draw', 'Puzzle', 'Play ball', 'Bubbles', 'Dance', 'Play outside', 'Playground', 'Sing']),
  BoardQuestion('snack', 'Which snack?', '🥨', ['Apple', 'Banana', 'Cheese', 'Grapes', 'Strawberry', 'Orange', 'Pear', 'Watermelon', 'Carrot', 'Cucumber', 'Egg', 'Cookie']),
  BoardQuestion('book', 'Which book?', '📚', ['Bear', 'Dinosaur', 'Train', 'Dog', 'Cat', 'Moon', 'Rocket', 'Bus', 'Whale', 'Lion', 'Duck', 'Robot']),
  BoardQuestion('pajamas', 'Which pajamas?', '🩳', ['Star', 'Heart', 'Rainbow', 'Dinosaur', 'Moon', 'Flower', 'Rabbit', 'Bear', 'Butterfly', 'Rocket']),
  BoardQuestion('one', 'Which one?', '🤔', []),
];

String _key(String title) => title.trim().toLowerCase();

final Map<String, BoardPicture> _pictures = {for (final p in kBoardPictures) _key(p.title): p};
final Map<String, BoardQuestion> _questions = {for (final q in kBoardQuestions) _key(q.title): q};

/// The bundled picture for a title, if there is one ("Banana" → 🍌).
String? boardEmoji(String title) => _pictures[_key(title)]?.emoji ?? kWordsByName[_key(title)]?.emoji;

/// The clip that says an item; null for words a parent made up (the frame has
/// no text-to-speech).
String? boardItemClip(String title) => _pictures[_key(title)]?.clip ?? kWordsByName[_key(title)]?.clip;

/// The clip that asks a choice board's question, if it's one of ours.
String? boardQuestionClip(String title) => _questions[_key(title)]?.clip;

/// "First!", "Then!": said before each card's own clip.
const String kBoardFirstClip = 'board_first';
const String kBoardThenClip = 'board_then';

/// Both cards done.
const String kBoardDoneClip = 'board_done';

/// Every clip only the boards use, with its line (voice.dart bundles them).
Map<String, String> boardVoiceLines() => {
      kBoardFirstClip: 'First.',
      kBoardThenClip: 'Then.',
      kBoardDoneClip: 'You did it! All done!',
      for (final p in kBoardPictures) p.clip: p.line,
      for (final q in kBoardQuestions) q.clip: q.title,
    };
